package main

import (
	"context"
	"errors"
	"slices"
	"sync"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/fiatjaf/khatru/policies"
	"github.com/nbd-wtf/go-nostr"
)

// The engine's load calls (lane E3): the apps read the Vault and ask the
// engine for "more"; the engine picks the relays (Router), merges the REQs
// (Planner), keeps one scroll-back point per relay and filter chunk
// (CursorBook) and writes what arrives into the Vault, where the apps read it
// (Loader). C ABI: relay_loads_cshared.go.
//
//   - loadOlder("following", until): the follows' notes older than until.
//   - loadProfile(pk, until): one person's notes older than until.
//   - loadThread(id, author, hint): a note's replies, reactions and zaps, and
//     the note itself when it isn't here.
//   - relayListsFor(pks): the directory's lists, fetched when missing.
//
// Every event is checked (id and signature, verifiedRelayEvent) before it is
// stored or returned. Notes go to /feed (feed kinds), where a live /feed REQ
// sees them arrive.

// loadResult is a load call's answer.
type loadResult struct {
	Stored    int            `json:"stored"`              // new notes written to /feed
	Done      bool           `json:"done"`                // every relay has nothing older
	Relays    int            `json:"relays"`              // relays asked
	Unreached []string       `json:"unreached,omitempty"` // authors no usable relay could be asked for
	Events    []*nostr.Event `json:"events,omitempty"`    // found but not written to /feed (loadThread: everything found)
	// Oldest: the oldest created_at among the notes this call brought (0:
	// none), so a caller paging back knows where this page reached.
	Oldest nostr.Timestamp `json:"oldest,omitempty"`
	Error  string          `json:"error,omitempty"`
	// seen: the notes this call already brought; several relays and the
	// re-plan send the same one (Tron, #3530 should-fix).
	seen map[string]bool
}

const loadPageLimit = plannerAuthorsPerFilter // notes per (relay, chunk) page

// A page load answers within loadPageBudget: the apps wait 8 s for an older
// page (Android EngineLoads, Tao #3521), and LoadOlderC("following") took
// 15.4 s when slow relays held the page. Missing relay lists get at most
// loadListsWait; the first pass's relays end at loadFirstPassBy, the re-plan
// pass's at loadPageBudget. A relay still sending then ends Short: what it
// sent is kept, its cursor stays for the next scroll. Variables for tests.
var (
	loadPageBudget  = 7 * time.Second
	loadListsWait   = 2 * time.Second
	loadFirstPassBy = 4500 * time.Millisecond
	loadReplanMin   = time.Second // less left than this: no re-plan pass
)

var errUnknownFeed = errors.New("unknown feed")

// loadBooks: one CursorBook per scroll ("following", "profile:<pk>"), reset
// when a load starts newer than the scroll's first until (back at the top).
var loadBooks struct {
	sync.Mutex
	m   map[string]*loadBook
	seq uint64
}

type loadBook struct {
	book   *cursorBook
	anchor nostr.Timestamp
	used   uint64
}

func bookFor(name string, until nostr.Timestamp) *cursorBook {
	loadBooks.Lock()
	defer loadBooks.Unlock()
	if loadBooks.m == nil {
		loadBooks.m = map[string]*loadBook{}
	}
	b := loadBooks.m[name]
	if b == nil || until > b.anchor {
		b = &loadBook{book: newCursorBook(), anchor: until}
		loadBooks.m[name] = b
	}
	loadBooks.seq++
	b.used = loadBooks.seq
	// Bounded (Tron, #3516 should-fix 6): past loadBooksMax scrolls, the
	// least recently used one is forgotten; scrolling it again starts from
	// its until, as a new scroll would.
	if len(loadBooks.m) > loadBooksMax {
		oldest := ""
		for k, v := range loadBooks.m {
			if oldest == "" || v.used < loadBooks.m[oldest].used {
				oldest = k
			}
		}
		delete(loadBooks.m, oldest)
	}
	return b.book
}

const loadBooksMax = 64

// routeEnvFor is the Router's input now: the owner's relays, the status
// book's holds, and the directory's lists for pks (fetched when missing,
// until ctx ends).
func routeEnvFor(ctx context.Context, pks []string, ownRead []string) routeEnv {
	return routeEnv{
		OwnRead:     ownRead,
		OwnWrite:    blastrRelays(),
		OwnDM:       dmRelays(),
		Lists:       relayDir.Get(ctx, pks),
		Unavailable: relayUnavailable,
	}
}

// loadOlder loads the next page older than until of a feed's notes.
func loadOlder(ctx context.Context, feed string, until nostr.Timestamp) loadResult {
	if feed != "following" {
		return loadResult{Error: errUnknownFeed.Error()}
	}
	set := ownerFollowSet(ctx)
	authors := make([]string, 0, len(set))
	for pk := range set {
		authors = append(authors, pk)
	}
	if len(authors) == 0 {
		return loadResult{Done: true}
	}
	start := time.Now()
	env := routeEnvFor(listsCtx(ctx), authors, feedSyncRelays())
	return loadPosts(ctx, start, env, authors, until, bookFor("following", until), true, func(ev *nostr.Event) bool {
		_, ok := set[ev.PubKey]
		return ok
	})
}

// loadProfile loads the next page older than until of one person's notes.
func loadProfile(ctx context.Context, pk string, until nostr.Timestamp) loadResult {
	if !nostr.IsValidPublicKey(pk) {
		return loadResult{Error: "bad pubkey"}
	}
	start := time.Now()
	env := routeEnvFor(listsCtx(ctx), []string{pk}, importSeedRelays())
	// A stranger's notes stay out of /feed, the follows' cache (Discovery
	// reads it as "posts from people you follow' web"): they come back in
	// Events only, like loadThread's (Tron #8 on #3521).
	store := feedKeeps(ctx)(pk)
	return loadPosts(ctx, start, env, []string{pk}, until, bookFor("profile:"+pk, until), store, func(ev *nostr.Event) bool {
		return ev.PubKey == pk
	})
}

// loadPosts asks the posts route for authors older than until: the owner's
// read relays for all of them, each extra relay for its own, one filter per
// 100 authors, each (relay, chunk) from its own cursor. A relay that fails
// is re-planned once.
//
// store: write what comes to /feed; else it comes back in Events. start is
// when the call began, for its time budget (loadPageBudget).
func loadPosts(ctx context.Context, start time.Time, env routeEnv, authors []string, until nostr.Timestamp, book *cursorBook, store bool, keep func(*nostr.Event) bool) loadResult {
	return loadPostsOf(ctx, start, env, authors, feedKinds, until, book, func(*nostr.Event) bool { return store }, keep)
}

// loadPostsOf is loadPosts for kinds, store saying per note whether it goes
// to /feed (else it comes back in Events). A note of a kind /feed doesn't
// take always comes back in Events.
func loadPostsOf(ctx context.Context, start time.Time, env routeEnv, authors []string, kinds []int, until nostr.Timestamp, book *cursorBook, store func(*nostr.Event) bool, keep func(*nostr.Event) bool) loadResult {
	plan := routePosts(env, authors, postsOptions{})
	byRelay := map[string][]string{}
	for _, k := range env.appendUsable(nil, env.OwnRead, true) {
		byRelay[k] = sortedUnique(authors)
	}
	for k, as := range plan.Extra {
		byRelay[k] = sortedUnique(append(byRelay[k], as...))
	}
	res := loadResult{Done: true}
	asked := map[string]map[string]bool{}
	pass := postsPass{until: until, book: book, keep: keep, store: store, kinds: kinds, by: start.Add(loadFirstPassBy), partly: map[string]bool{}}
	failed := askPostsPage(ctx, byRelay, pass, &res, asked)
	pass.by = start.Add(loadPageBudget)
	if len(failed) > 0 && ctx.Err() == nil && time.Until(pass.by) < loadReplanMin {
		// No time for a second pass: their authors wait for the next scroll.
		for _, as := range failed {
			res.Unreached = append(res.Unreached, as...)
		}
	} else if len(failed) > 0 && ctx.Err() == nil {
		again, unreached := replanFailed(env, failed, asked, postsOptions{})
		res.Unreached = append(res.Unreached, unreached...)
		if len(again) > 0 {
			// No third pass: what fails now is unreached this time.
			for _, as := range askPostsPage(ctx, again, pass, &res, asked) {
				res.Unreached = append(res.Unreached, as...)
			}
		}
	}
	res.Unreached = slices.DeleteFunc(sortedUnique(res.Unreached), func(a string) bool { return pass.partly[a] })
	return res
}

// postsPass is one pass of loadPosts.
type postsPass struct {
	until nostr.Timestamp
	book  *cursorBook
	keep  func(*nostr.Event) bool
	store func(*nostr.Event) bool // to /feed, else into res.Events
	kinds []int
	by    time.Time // each relay's REQ ends by then
	// partly: authors a relay sent notes for before it ended Short;
	// not reported unreached when nothing else can be asked for them.
	partly map[string]bool
}

// askPostsPage sends one page per (relay, chunk) and moves their cursors.
// Returns the relays that sent no EOSE, with the authors they carried. One
// that sent notes before pass.by ended Short: its notes are kept and its
// cursor stays.
func askPostsPage(ctx context.Context, byRelay map[string][]string, pass postsPass, res *loadResult, asked map[string]map[string]bool) map[string][]string {
	until, book, keep := pass.until, pass.book, pass.keep
	type askMeta struct {
		relay, key string
		authors    []string
	}
	var asks []planAsk
	var meta []askMeta
	for _, relay := range slices.Sorted(mapKeys(byRelay)) {
		for chunk := range slices.Chunk(byRelay[relay], plannerAuthorsPerFilter) {
			f := nostr.Filter{Kinds: slices.Clone(pass.kinds), Authors: chunk, Limit: loadPageLimit}
			key := cursorKey(relay, filterChunkID(f))
			u, done := book.get(key)
			if done {
				continue
			}
			// A key that isn't done goes on from its own cursor, even when
			// the caller's until is older (the app sends the bottom of what
			// it shows): a relay cut Short, or a full page that stopped
			// above the bottom, would otherwise never be asked for the span
			// between (Tron, #3525 should-fix 2).
			next := until
			if u != nil {
				next = *u
			}
			f.Until = &next
			if u == nil {
				book.set(key, &next)
			}
			asks = append(asks, planAsk{Relay: relay, Filter: f, By: pass.by})
			meta = append(meta, askMeta{relay: relay, key: key, authors: chunk})
			noteAsked(asked, relay, chunk)
		}
	}
	relays := map[string]bool{}
	failed := map[string][]string{}
	answers := relayPlan.AskAll(ctx, asks)
	var evs []*nostr.Event
	for i, ans := range answers {
		m := meta[i]
		relays[m.relay] = true
		// The planner checked ids and signatures and worked out the page
		// (a merged filter that came back full keeps this key going).
		var mine []*nostr.Event
		for _, ev := range ans.Events {
			if keep(ev) {
				mine = append(mine, ev)
			}
		}
		if ans.failed() {
			res.Done = false
			// Re-planned either way (their other relays may have the rest);
			// a relay that sent notes ended Short: keep what came, leave the
			// cursor for the next scroll, and its authors aren't unreached.
			failed[m.relay] = append(failed[m.relay], m.authors...)
			for _, ev := range ans.Events { // only authors it sent notes for (Tron, #3525 low)
				pass.partly[ev.PubKey] = true
			}
			evs = append(evs, mine...)
			continue
		}
		page := pageOf(ans.Events)
		if ans.Page != nil {
			page = *ans.Page
		}
		if done, _ := book.apply(m.key, loadPageLimit, page); !done {
			res.Done = false
		}
		evs = append(evs, mine...)
	}
	res.Relays += len(relays)
	var toFeed []*nostr.Event
	if res.seen == nil {
		res.seen = map[string]bool{}
	}
	for _, ev := range evs {
		if res.seen[ev.ID] {
			continue
		}
		res.seen[ev.ID] = true
		if res.Oldest == 0 || ev.CreatedAt < res.Oldest {
			res.Oldest = ev.CreatedAt
		}
		if pass.store(ev) && slices.Contains(feedKinds, ev.Kind) {
			toFeed = append(toFeed, ev)
		} else {
			res.Events = append(res.Events, ev)
		}
	}
	res.Stored += storeLoaded(ctx, toFeed)
	return failed
}

// loadThread loads a note's replies, reactions, reposts and zaps from the
// replies route, and the note itself, tier by tier, when nothing has it.
func loadThread(ctx context.Context, id, author, hint string) loadResult {
	if !nostr.IsValid32ByteHex(id) {
		return loadResult{Error: "bad id"}
	}
	var pks []string
	if author != "" {
		pks = []string{author}
	}
	// The same budget as loadPosts (loadPageBudget): lists get loadListsWait,
	// the replies route's REQs end by loadFirstPassBy, and what's left goes
	// to re-asking for a relay that didn't answer and to the note's tiers.
	// A relay still sending when its REQ ends keeps what it sent.
	start := time.Now()
	end := start.Add(loadPageBudget)
	env := routeEnvFor(listsCtx(ctx), pks, importSeedRelays())
	relays := routeReplies(env, author, hint)
	about := nostr.Filter{Tags: nostr.TagMap{"e": []string{id}}, Kinds: []int{nostr.KindTextNote, nostr.KindComment, nostr.KindRepost, nostr.KindGenericRepost, nostr.KindReaction, nostr.KindZap}, Limit: 500}
	// Limit 1 so the REQ this joins stays capped: one filter with no limit
	// keeps the whole REQ open until EOSE or the idle timeout.
	self := nostr.Filter{IDs: []string{id}, Limit: 1}
	res := loadResult{Relays: len(relays), Done: true}
	seen := map[string]bool{}
	haveNote := storedEventByID(id) != nil
	add := func(ev *nostr.Event) { // checked by the planner
		if ev == nil || seen[ev.ID] {
			return
		}
		seen[ev.ID] = true
		if ev.ID == id {
			haveNote = true
		}
		res.Events = append(res.Events, ev)
	}
	asked := map[string]bool{}
	// ask sends filters to relays, each REQ ending by by; returns the relays
	// that sent no EOSE.
	ask := func(relays []string, by time.Time, filters ...nostr.Filter) []string {
		var asks []planAsk
		for _, r := range relays {
			asked[askKey(r)] = true
			for _, f := range filters {
				asks = append(asks, planAsk{Relay: r, Filter: f, By: by})
			}
		}
		var failed []string
		for i, ans := range relayPlan.AskAll(ctx, asks) {
			for _, ev := range ans.Events {
				add(ev)
			}
			if ans.failed() && !slices.Contains(failed, asks[i].Relay) {
				failed = append(failed, asks[i].Relay)
			}
		}
		return failed
	}
	timeLeft := func() bool { return ctx.Err() == nil && time.Until(end) >= loadReplanMin }

	failed := ask(relays, start.Add(loadFirstPassBy), about, self)
	if len(failed) > 0 {
		res.Done = false
		// Re-planned once: the replies route with the failed relays left
		// out, asking only relays not asked yet.
		if timeLeft() {
			dead := map[string]bool{}
			for _, r := range failed {
				dead[askKey(r)] = true
			}
			again := env
			prev := env.Unavailable
			again.Unavailable = func(k string) bool { return dead[k] || (prev != nil && prev(k)) }
			var fresh []string
			for _, r := range routeReplies(again, author, hint) {
				if !asked[askKey(r)] {
					fresh = append(fresh, r)
				}
			}
			if len(fresh) > 0 {
				res.Relays += len(fresh)
				ask(fresh, end, about, self)
			}
		}
	}
	if !haveNote {
		for _, tier := range routeNote(env, author, hint) {
			if haveNote || !timeLeft() {
				break
			}
			var fresh []string
			for _, r := range tier {
				if !asked[askKey(r)] {
					fresh = append(fresh, r)
				}
			}
			if len(fresh) == 0 {
				continue
			}
			res.Relays += len(fresh)
			// Each tier gets what a re-plan pass would, never past end.
			by := time.Now().Add(loadPageBudget - loadFirstPassBy)
			if by.After(end) {
				by = end
			}
			if len(ask(fresh, by, self)) > 0 {
				res.Done = false
			}
		}
	}
	// Only the owner's and the follows' notes go to /feed, the follows'
	// cache; strangers' replies come back in Events only (Tron, #3516
	// must-fix 2).
	keeps := feedKeeps(ctx)
	var mine []*nostr.Event
	for _, ev := range res.Events {
		if keeps(ev.PubKey) {
			mine = append(mine, ev)
		}
	}
	res.Stored = storeLoaded(ctx, mine)
	return res
}

// feedKeeps says whose notes /feed (the follows' cache) takes: the owner's,
// the vault accounts' and the follows'.
func feedKeeps(ctx context.Context) func(pk string) bool {
	follows := ownerFollowSet(ctx)
	owners := whitelist()
	return func(pk string) bool {
		_, follow := follows[pk]
		_, owner := owners[pk]
		return follow || owner || pk == config.OwnerPubKey
	}
}

// listsCtx bounds the wait for missing relay lists (loadListsWait); held
// lists come at once either way. Its cancel runs when ctx ends.
func listsCtx(ctx context.Context) context.Context {
	c, cancel := context.WithTimeout(ctx, loadListsWait)
	context.AfterFunc(c, cancel)
	return c
}

// relayListsFor is the directory's lists for pks, fetched when missing.
type relayListsJSON struct {
	Write []string `json:"write"`
	Read  []string `json:"read"`
	DM    []string `json:"dm"`
	// CreatedAt / DMCreatedAt: the 10002's and the 10050's created_at (0:
	// none held), so an app can tell which of two lists is newer.
	CreatedAt   nostr.Timestamp `json:"created_at"`
	DMCreatedAt nostr.Timestamp `json:"dm_created_at"`
}

func relayListsFor(ctx context.Context, pks []string) map[string]relayListsJSON {
	out := map[string]relayListsJSON{}
	for pk, l := range relayDir.Get(ctx, pks) {
		j := relayListsJSON{Write: l.Write, Read: l.Read, DM: l.DM}
		if l.Relays != nil {
			j.CreatedAt = l.Relays.CreatedAt
		}
		if l.DMEvent != nil {
			j.DMCreatedAt = l.DMEvent.CreatedAt
		}
		out[pk] = j
	}
	return out
}

// loaderWriteRules are /feed's write rules (feedWriteRules) for what the
// engine itself fetched (Tron, #3516 must-fix 2): no future timestamps, no
// base64 media, feed kinds only, nothing with a signed delete held. The
// per-IP rate limit is left out: it meters writers connecting to /feed,
// and the engine's own feed sync stores without it too.
func loaderWriteRules(db DBBackend) []func(context.Context, *nostr.Event) (bool, string) {
	return []func(context.Context, *nostr.Event) (bool, string){
		policies.PreventTimestampsInTheFuture(maxFutureSkew),
		policies.RejectEventsWithBase64Media,
		OnlyFeedKinds,
		MustNotBeDeleted(db),
	}
}

// storeLoaded is the Loader: what passes /feed's write rules goes to /feed,
// and live /feed readers are told. Returns how many were new.
func storeLoaded(ctx context.Context, evs []*nostr.Event) int {
	if feedDB == nil {
		return 0
	}
	wdb := eventstore.RelayWrapper{Store: feedDB}
	// What /feed holds already: a page from an inclusive cursor repeats
	// its boundary note.
	have := map[string]bool{}
	var ids []string
	for _, ev := range evs {
		ids = append(ids, ev.ID)
	}
	for chunk := range slices.Chunk(ids, 500) {
		if got, err := wdb.QuerySync(ctx, nostr.Filter{IDs: chunk, Limit: len(chunk)}); err == nil {
			for _, ev := range got {
				have[ev.ID] = true
			}
		}
	}
	rules := loaderWriteRules(feedDB)
	n := 0
next:
	for _, ev := range evs {
		if have[ev.ID] {
			continue
		}
		for _, reject := range rules {
			if no, _ := reject(ctx, ev); no {
				continue next
			}
		}
		have[ev.ID] = true
		if err := wdb.Publish(ctx, *ev); err != nil {
			continue
		}
		n++
		if feedRelay != nil {
			feedRelay.BroadcastEvent(ev)
		}
	}
	return n
}

func mapKeys[V any](m map[string]V) func(func(string) bool) {
	return func(yield func(string) bool) {
		for k := range m {
			if !yield(k) {
				return
			}
		}
	}
}
