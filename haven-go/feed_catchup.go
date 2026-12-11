package main

// Catch Up feed (local DVM): the newest post of each person you follow,
// newest first. One note per person, so a quiet friend's one post this week
// sits next to a busy account's latest instead of under its fifty.
//
// The follow list comes from the app (the active account's, which the relay
// does not know when several accounts share it). Notes come from the local
// stores first: feedsync keeps the follows' recent notes in feedDB. Only the
// people with nothing local are asked of the network, through the Router
// (their own relays) and the Planner, in one bounded pass.

import (
	"context"
	"sort"
	"strings"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
)

const (
	// How far back a person's latest post may be and still show.
	catchUpWindow = 14 * 24 * time.Hour
	// Posts read per person locally: enough to step over a few replies to
	// find their latest post of their own.
	catchUpPerAuthor = 8
	// Most people one Catch Up lists.
	catchUpMaxNotes = 500
	// Pages per (relay, 100 people) on the network: their newest posts are
	// on the first; a second catches a busy hundred.
	catchUpPages = 2
	// How long Catch Up waits on missing relay lists.
	catchUpListsWait = 4 * time.Second
)

// catchUpKinds are the posts Catch Up shows: notes and articles.
var catchUpKinds = []int{1, 30023}

// pickLatestPerAuthor keeps, for each wanted author, their newest post that
// is not a reply, within the window and not dated in the future. Sorted
// newest first, ties broken on id so the order is total.
func pickLatestPerAuthor(events []*nostr.Event, wanted map[string]struct{}, now time.Time) []PopularNote {
	since := now.Add(-catchUpWindow).Unix()
	ahead := now.Add(popularMaxClockSkew).Unix()
	best := make(map[string]*nostr.Event, len(wanted))
	for _, ev := range events {
		if ev == nil {
			continue
		}
		if _, ok := wanted[ev.PubKey]; !ok {
			continue
		}
		at := int64(ev.CreatedAt)
		if at < since || at > ahead || (ev.Kind == 1 && isReplyNote(ev)) {
			continue
		}
		if cur := best[ev.PubKey]; cur == nil || at > int64(cur.CreatedAt) || (at == int64(cur.CreatedAt) && ev.ID < cur.ID) {
			best[ev.PubKey] = ev
		}
	}
	out := make([]PopularNote, 0, len(best))
	for _, ev := range best {
		out = append(out, toPopularNote(ev, float64(ev.CreatedAt)))
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].CreatedAt != out[j].CreatedAt {
			return out[i].CreatedAt > out[j].CreatedAt
		}
		return out[i].ID < out[j].ID
	})
	if len(out) > catchUpMaxNotes {
		out = out[:catchUpMaxNotes]
	}
	return out
}

// toPopularNote is the shape every local DVM feed returns.
func toPopularNote(ev *nostr.Event, score float64) PopularNote {
	tags := make([][]string, len(ev.Tags))
	for i, tag := range ev.Tags {
		tags[i] = []string(tag)
	}
	return PopularNote{
		ID: ev.ID, PubKey: ev.PubKey, Content: ev.Content, CreatedAt: int64(ev.CreatedAt),
		Tags: tags, Kind: ev.Kind, Score: score,
	}
}

// normalizeFollows lowercases, drops anything that is not a hex pubkey and
// de-duplicates, keeping order.
func normalizeFollows(follows []string) []string {
	seen := make(map[string]struct{}, len(follows))
	out := make([]string, 0, len(follows))
	for _, pk := range follows {
		pk = strings.ToLower(strings.TrimSpace(pk))
		if len(pk) != 64 || !isHex(pk) {
			continue
		}
		if _, dup := seen[pk]; dup {
			continue
		}
		seen[pk] = struct{}{}
		out = append(out, pk)
	}
	return out
}

func isHex(s string) bool {
	for _, c := range s {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// fetchCatchUpFromNetwork asks for the posts of the people nothing local
// had, through the Router and the Planner (lane E3): each person on their
// own write relays (posts route, the directory's lists) plus the owner's read
// relays, one REQ per relay, 100 people per filter. A relay that doesn't
// answer is re-planned once onto the people's other relays. A variable so a
// test can see whether it was reached.
var fetchCatchUpFromNetwork = func(ctx context.Context, authors []string, since nostr.Timestamp) []*nostr.Event {
	if pool == nil || len(authors) == 0 {
		return nil
	}
	fetchCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	// The lists: held ones at once, missing ones fetched for a few seconds
	// at most, so the notes keep most of the budget.
	dirCtx, dirCancel := context.WithTimeout(fetchCtx, catchUpListsWait)
	env := routeEnvFor(dirCtx, authors, importSeedRelays())
	dirCancel()
	byRelay := map[string][]string{}
	for _, k := range env.appendUsable(nil, env.OwnRead, true) {
		byRelay[k] = authors
	}
	for k, as := range routePosts(env, authors, postsOptions{}).Extra {
		byRelay[k] = sortedUnique(append(byRelay[k], as...))
	}
	if len(byRelay) == 0 {
		return nil
	}
	var out []*nostr.Event
	keep := func(ev *nostr.Event) { out = append(out, ev) } // plannedPaged: one at a time, once per id
	asked := map[string]map[string]bool{}
	read := func(byRelay map[string][]string) map[string][]string {
		asks := map[string][]pagedAsk{}
		for r, as := range byRelay {
			noteAsked(asked, r, as)
			asks[r] = []pagedAsk{{Filter: nostr.Filter{Kinds: catchUpKinds, Authors: as, Since: &since}}}
		}
		failed := map[string][]string{}
		for r, o := range plannedPaged(fetchCtx, asks, catchUpPages, 0, keep) {
			if o[0].Silent {
				failed[r] = byRelay[r]
			}
		}
		return failed
	}
	if failed := read(byRelay); len(failed) > 0 && fetchCtx.Err() == nil {
		if again, _ := replanFailed(env, failed, asked, postsOptions{}); len(again) > 0 {
			read(again)
		}
	}
	return dedupeEvents(out)
}

// dedupeEvents keeps the first of each id (two passes may both send one).
func dedupeEvents(evs []*nostr.Event) []*nostr.Event {
	seen := make(map[string]bool, len(evs))
	out := evs[:0]
	for _, ev := range evs {
		if !seen[ev.ID] {
			seen[ev.ID] = true
			out = append(out, ev)
		}
	}
	return out
}

// queryLocalPerAuthor reads each author's newest posts from the local stores.
func queryLocalPerAuthor(ctx context.Context, authors []string, since nostr.Timestamp) []*nostr.Event {
	var out []*nostr.Event
	for _, db := range []DBBackend{feedDB, outboxDB} {
		if db == nil {
			continue
		}
		wdb := eventstore.RelayWrapper{Store: db}
		for _, pk := range authors {
			if ctx.Err() != nil {
				return out
			}
			evs, err := wdb.QuerySync(ctx, nostr.Filter{Kinds: catchUpKinds, Authors: []string{pk}, Since: &since, Limit: catchUpPerAuthor})
			if err != nil {
				continue
			}
			out = append(out, evs...)
		}
	}
	return out
}

// computeCatchUpNotes answers the Catch Up feed for these follows.
func computeCatchUpNotes(ctx context.Context, follows []string) ([]PopularNote, error) {
	now := time.Now()
	authors := normalizeFollows(follows)
	if len(authors) == 0 {
		return []PopularNote{}, nil
	}
	wanted := make(map[string]struct{}, len(authors))
	for _, pk := range authors {
		wanted[pk] = struct{}{}
	}
	since := nostr.Timestamp(now.Add(-catchUpWindow).Unix())

	events := queryLocalPerAuthor(ctx, authors, since)
	have := make(map[string]struct{}, len(events))
	for _, n := range pickLatestPerAuthor(events, wanted, now) {
		have[n.PubKey] = struct{}{}
	}
	missing := make([]string, 0, len(authors)-len(have))
	for _, pk := range authors {
		if _, ok := have[pk]; !ok {
			missing = append(missing, pk)
		}
	}
	events = append(events, fetchCatchUpFromNetwork(ctx, missing, since)...)
	return pickLatestPerAuthor(events, wanted, now), nil
}
