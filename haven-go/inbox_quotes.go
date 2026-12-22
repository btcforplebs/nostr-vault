package main

import (
	"cmp"
	"context"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
)

// Quotes of your notes that don't tag you. Primal Web quotes with only
// ["e",<your note>,"","mention"] and noStrudel with only ["q",<your note>],
// neither with a p tag for you, so the #p pull never saw them (Logen's
// quote 3d900836, 2026-12-18). A second pull asks for #q and kind-1 #e on
// your own recent note ids; the gate keeps what quotes one of them for the
// account that wrote it (quotedAccounts), and an inbox read for that
// account's #p serves it (withOwnerQuotes).

const (
	// ownerQuoteWindow is how far back your notes are watched for quotes.
	ownerQuoteWindow = 30 * 24 * time.Hour
	// ownerQuoteIDsMax caps the ids watched: the newest ones.
	ownerQuoteIDsMax = 500
	// ownerQuoteChunk is the ids in one filter. With the cap that is at
	// most 5 chunks x 2 filters = 10 filters, sent in one REQ per relay.
	ownerQuoteChunk = 100
)

// ownerQuotableKinds are the kinds of your own posts a quote is looked for on.
var ownerQuotableKinds = []int{
	nostr.KindTextNote, nostr.KindComment, nostr.KindArticle, 9802, 1068,
	20, 21, 22, 1063, 1222, 1244, 34235, 34236,
}

// inboxQuoteKinds are the kinds a p-less quote is pulled and kept as. A
// mention e-tag is only read on kind 1, where NIP-10 gives "mention" its
// meaning.
var inboxQuoteKinds = []int{nostr.KindTextNote, nostr.KindComment}

// ownerQuoteTargets is the ids of accounts' own posts from the quote window,
// newest first, at most ownerQuoteIDsMax.
func ownerQuoteTargets(ctx context.Context, accounts []string) []string {
	if outboxDB == nil || len(accounts) == 0 {
		return nil
	}
	qctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	since := nostr.Timestamp(time.Now().Add(-ownerQuoteWindow).Unix())
	ch, err := outboxDB.QueryEvents(qctx, nostr.Filter{
		Authors: accounts,
		Kinds:   slices.Clone(ownerQuotableKinds),
		Since:   &since,
		Limit:   ownerQuoteIDsMax,
	})
	if err != nil {
		return nil
	}
	var ids []string
	for ev := range ch {
		if len(ids) < ownerQuoteIDsMax && !slices.Contains(ids, ev.ID) {
			ids = append(ids, ev.ID)
		}
	}
	return ids
}

// inboxQuoteFilters is the quote pull for ids: per chunk one #q filter and
// one kind-1 #e filter, each with kinds (tag_filters_need_kinds_test).
func inboxQuoteFilters(ids []string, since *nostr.Timestamp) nostr.Filters {
	var fs nostr.Filters
	for chunk := range slices.Chunk(ids, ownerQuoteChunk) {
		fs = append(fs,
			nostr.Filter{Kinds: slices.Clone(inboxQuoteKinds), Tags: nostr.TagMap{"q": slices.Clone(chunk)}, Since: since},
			nostr.Filter{Kinds: []int{nostr.KindTextNote}, Tags: nostr.TagMap{"e": slices.Clone(chunk)}, Since: since},
		)
	}
	return fs
}

// quoteRefs is what ev quotes: its q tags, and on kind 1 its e tags marked
// "mention".
func quoteRefs(ev *nostr.Event) postRefs {
	return collectPostRefs(ev, func(tag nostr.Tag) bool {
		return tag[0] == "q" || (ev.Kind == nostr.KindTextNote && tag[0] == "e" && len(tag) >= 4 && tag[3] == "mention")
	})
}

// quotedAccounts is the vault's accounts whose post ev quotes, checked in
// the outbox like engagesPostBy, in whitelist order.
func quotedAccounts(ctx context.Context, ev *nostr.Event) []string {
	if !slices.Contains(inboxQuoteKinds, ev.Kind) {
		return nil
	}
	refs := quoteRefs(ev)
	if refs.count() == 0 {
		return nil
	}
	var accounts []string
	for account := range whitelist() {
		if pointsAtPostBy(ctx, refs, map[string]struct{}{account: {}}) {
			accounts = append(accounts, account)
		}
	}
	slices.Sort(accounts)
	return accounts
}

// quotesSince is where the quote pull starts: the whole quote window when
// full (first pull, then once a day), else the last answered round less 10
// minutes, like givenZapsSince.
func quotesSince(state *syncState, now time.Time, full bool) nostr.Timestamp {
	window := nostr.Timestamp(now.Add(-ownerQuoteWindow).Unix())
	if full {
		return window
	}
	since := nostr.Timestamp(state.mark("owner_quotes", int64(window), int64(window)))
	if since > window {
		since -= 600
	}
	return since
}

// quotePull fetches the quotes of accounts' recent posts since since from
// relays, one REQ per relay, and hands each to fn. It reports whether any
// relay answered; with no posts to watch there is nothing to ask and that
// counts as answered.
func quotePull(ctx context.Context, relays, accounts []string, since nostr.Timestamp, fn func(nostr.RelayEvent)) bool {
	ids := ownerQuoteTargets(ctx, accounts)
	if len(ids) == 0 {
		return true
	}
	return fetchAnsweredFilters(ctx, relays, inboxQuoteFilters(ids, &since), fn) > 0
}

// pullOwnerQuotes is a catch-up round's quote pull: the whole window once a
// day (and on the first round), else since the last answered round. When it
// was answered the "owner_quotes" mark moves to roundStart; the round saves
// the state.
func pullOwnerQuotes(ctx context.Context, state *syncState, relays, accounts []string, roundStart nostr.Timestamp, fn func(nostr.RelayEvent)) {
	if ctx.Err() != nil {
		return
	}
	now := time.Now()
	full := dailyDue(state, "owner_quotes_full", now)
	if !quotePull(ctx, relays, accounts, quotesSince(state, now, full), fn) || ctx.Err() != nil {
		return
	}
	state.setMark("owner_quotes", int64(roundStart))
	if full {
		state.setMark("owner_quotes_full", int64(roundStart))
	}
}

// quoteTargetsCache keeps ownerQuoteTargets for a minute: every inbox read
// for an account's #p asks for it.
var quoteTargetsCache struct {
	mu  sync.Mutex
	key string
	at  time.Time
	ids []string
}

func cachedOwnerQuoteTargets(ctx context.Context, accounts []string) []string {
	key := strings.Join(accounts, ",")
	c := &quoteTargetsCache
	c.mu.Lock()
	if c.key == key && time.Since(c.at) < time.Minute {
		ids := c.ids
		c.mu.Unlock()
		return ids
	}
	c.mu.Unlock()
	ids := ownerQuoteTargets(ctx, accounts)
	c.mu.Lock()
	c.key, c.at, c.ids = key, time.Now(), ids
	c.mu.Unlock()
	return ids
}

// ownerQuoteReads is the extra store reads that find the stored quotes of
// the posts ids for an inbox read f: f without its #p, asking #q (and on
// kind 1, #e) for each chunk of ids. Nil when f asks no quote kind.
func ownerQuoteReads(f nostr.Filter, ids []string) []nostr.Filter {
	var reads []nostr.Filter
	for chunk := range slices.Chunk(ids, ownerQuoteChunk) {
		for _, tag := range []string{"q", "e"} {
			kinds := inboxQuoteKinds
			if tag == "e" {
				kinds = []int{nostr.KindTextNote}
			}
			var want []int
			for _, k := range f.Kinds {
				if slices.Contains(kinds, k) && !slices.Contains(want, k) {
					want = append(want, k)
				}
			}
			if len(want) == 0 {
				continue
			}
			r := f
			r.Kinds = want
			// Replies e-tag the same posts and are dropped after the read
			// (quotesOneOf), so it reads past them.
			r.Limit = max(f.Limit, 100) + 200
			r.Tags = nostr.TagMap{tag: slices.Clone(chunk)}
			reads = append(reads, r)
		}
	}
	return reads
}

// quotesOneOf reports whether ev quotes one of ids (a q tag, or on kind 1 an
// e tag marked "mention"): a reply that merely e-tags one is not a quote.
func quotesOneOf(ev *nostr.Event, ids map[string]struct{}) bool {
	for _, id := range quoteRefs(ev).ids {
		if _, ok := ids[id]; ok {
			return true
		}
	}
	return false
}

// withOwnerQuotes wraps an inbox QueryEvents hook so a read for an account's
// #p also returns the stored quotes of that account's recent posts that
// don't tag it, merged newest first within the read's limit. Reads that name
// no account, search, ask by id or by another tag, and negentropy sessions
// are left as they were.
func withOwnerQuotes(query func(context.Context, nostr.Filter) (chan *nostr.Event, error)) func(context.Context, nostr.Filter) (chan *nostr.Event, error) {
	return func(ctx context.Context, f nostr.Filter) (chan *nostr.Event, error) {
		accounts := quoteReadAccounts(f)
		if len(accounts) == 0 || eventstore.IsNegentropySession(ctx) {
			return query(ctx, f)
		}
		ids := cachedOwnerQuoteTargets(ctx, accounts)
		reads := ownerQuoteReads(f, ids)
		if len(reads) == 0 {
			return query(ctx, f)
		}
		idSet := make(map[string]struct{}, len(ids))
		for _, id := range ids {
			idSet[id] = struct{}{}
		}
		var quotes []*nostr.Event
		seen := map[string]struct{}{}
		for _, r := range reads {
			ch, err := query(ctx, r)
			if err != nil || ch == nil {
				continue
			}
			for ev := range ch {
				if _, dup := seen[ev.ID]; dup || !quotesOneOf(ev, idSet) {
					continue
				}
				seen[ev.ID] = struct{}{}
				quotes = append(quotes, ev)
			}
		}
		main, err := query(ctx, f)
		if err != nil || len(quotes) == 0 {
			return main, err
		}
		all := quotes
		if main != nil {
			for ev := range main {
				if _, dup := seen[ev.ID]; !dup {
					seen[ev.ID] = struct{}{}
					all = append(all, ev)
				}
			}
		}
		slices.SortFunc(all, func(a, b *nostr.Event) int {
			if a.CreatedAt != b.CreatedAt {
				return cmp.Compare(b.CreatedAt, a.CreatedAt)
			}
			return strings.Compare(a.ID, b.ID)
		})
		if f.Limit > 0 && len(all) > f.Limit {
			all = all[:f.Limit]
		}
		out := make(chan *nostr.Event, len(all))
		for _, ev := range all {
			out <- ev
		}
		close(out)
		return out, nil
	}
}

// quoteReadAccounts is the vault's accounts a plain inbox read names in #p,
// or nil when the read is not one withOwnerQuotes widens.
func quoteReadAccounts(f nostr.Filter) []string {
	if f.Search != "" || len(f.IDs) > 0 || len(f.Kinds) == 0 || len(f.Tags) != 1 || f.LimitZero {
		return nil
	}
	own := whitelist()
	var accounts []string
	for _, pk := range f.Tags["p"] {
		if _, ok := own[pk]; ok && !slices.Contains(accounts, pk) {
			accounts = append(accounts, pk)
		}
	}
	slices.Sort(accounts)
	return accounts
}
