package main

import (
	"context"
	"encoding/json"
	"log/slog"
	"path/filepath"
	"runtime"
	"slices"
	"sync"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// RelayDirectory (relay loading plan, lane E1;
// RESEARCH/NV_RELAY_LOADING_HOLISTIC_PLAN_2026_12_11.md §1): the one place
// the engine keeps everyone's relay lists, kind 10002 (NIP-65) and 10050
// (DM inbox). The rules are docs/relay-loading/vectors.json "directory":
//
//   - The lists are kept in the Vault, in the feed store, and served on /feed
//     to a filter that names those kinds (routes_lists.go). /lists is the
//     owner's list history, a different thing.
//   - A list is fresh for 24 h after it was fetched; "no list" for 1 h. A stale
//     list is served at once and fetched again behind.
//   - A pubkey not used for 24 h is dropped from the Vault (the vault's own
//     accounts never are).
//   - One fetcher: pubkeys asked within 100 ms of the first ask go out as one
//     REQ per 500 sorted authors, kinds [10002, 10050], to the owner's read
//     relays plus the two indexers. A pubkey already in flight joins that
//     request instead of asking again.
//   - A list that arrives on any engine socket (the pool's event middleware)
//     or is written to /feed or the outbox is filed here too. Newest
//     created_at wins; on a tie the lowest id (NIP-01).
//
// Times are kept per vault (account folder): an account switch starts a new
// directory, since its lists sit in that account's feed store.

const (
	kindDMRelayList = 10050

	dirFreshFor      = 24 * time.Hour
	dirNoneFreshFor  = time.Hour
	dirKeepAfterUse  = 24 * time.Hour
	dirBatchWindow   = 100 * time.Millisecond
	dirBatchMax      = 500
	dirFetchTimeout  = 8 * time.Second
	dirSweepEvery    = time.Hour
	dirSaveEvery     = 5 * time.Minute
	dirCaptureBuffer = 1024
	// dirEmptyRetry: after a batch got no event at all, its pubkeys wait this
	// long before they are asked again.
	dirEmptyRetry = time.Minute
)

// directoryStateFile keeps fetched-at and last-used per pubkey, beside the
// sync states, so a relay restart neither refetches fresh lists nor forgets
// what went unused.
var directoryStateFile = "db/relay_directory.json"

var directoryKinds = []int{nostr.KindRelayListMetadata, kindDMRelayList}

// directoryIndexers are the two relays asked for relay lists besides the
// owner's read relays (vectors constants.indexers).
var directoryIndexers = []string{"wss://purplepag.es", "wss://user.kindpag.es"}

func isDirectoryKind(k int) bool { return k == nostr.KindRelayListMetadata || k == kindDMRelayList }

// RelayLists is one person's lists as the directory knows them. A nil slice
// means no event of that kind; an empty one a list with nothing usable in it.
type RelayLists struct {
	Pubkey string
	Write  []string
	Read   []string
	DM     []string
	// Relays and DMEvent are the events the lists come from (nil: none).
	Relays  *nostr.Event
	DMEvent *nostr.Event
}

// HasList: a 10002 or a 10050 is known.
func (l RelayLists) HasList() bool { return l.Relays != nil || l.DMEvent != nil }

// parseRelayLists reads l's events: 10002 "r" tags (unmarked = read and
// write), 10050 "relay" tags, each URL normalised (outboxRelayKey), unusable
// ones dropped, order kept, no duplicates.
func parseRelayLists(pk string, relays, dm *nostr.Event) RelayLists {
	out := RelayLists{Pubkey: pk, Relays: relays, DMEvent: dm}
	if relays != nil {
		out.Write, out.Read = []string{}, []string{}
		for _, tag := range relays.Tags {
			if len(tag) < 2 || tag[0] != "r" {
				continue
			}
			k, ok := outboxRelayKey(tag[1])
			if !ok {
				continue
			}
			marker := ""
			if len(tag) >= 3 {
				marker = tag[2]
			}
			if (marker == "" || marker == "write") && !slices.Contains(out.Write, k) {
				out.Write = append(out.Write, k)
			}
			if (marker == "" || marker == "read") && !slices.Contains(out.Read, k) {
				out.Read = append(out.Read, k)
			}
		}
	}
	if dm != nil {
		out.DM = []string{}
		for _, tag := range dm.Tags {
			if len(tag) < 2 || tag[0] != "relay" {
				continue
			}
			if k, ok := outboxRelayKey(tag[1]); ok && !slices.Contains(out.DM, k) {
				out.DM = append(out.DM, k)
			}
		}
	}
	return out
}

// newerReplaceable: a replaces b (NIP-01: newer created_at, then lower id).
func newerReplaceable(a, b *nostr.Event) bool {
	if b == nil {
		return true
	}
	if a.CreatedAt != b.CreatedAt {
		return a.CreatedAt > b.CreatedAt
	}
	return a.ID < b.ID
}

// dirFreshness is vectors directory.freshness: "evict", "fresh", "stale" or
// "missing". fetched zero = never fetched (stale).
func dirFreshness(now time.Time, known bool, hasList bool, fetched, used time.Time) string {
	if !known {
		return "missing"
	}
	if !used.IsZero() && now.Sub(used) > dirKeepAfterUse {
		return "evict"
	}
	ttl := dirNoneFreshFor
	if hasList {
		ttl = dirFreshFor
	}
	if !fetched.IsZero() && now.Sub(fetched) < ttl {
		return "fresh"
	}
	return "stale"
}

type dirRecord struct {
	relays, dm *nostr.Event
	loaded     bool      // the store was read for this pubkey
	hasList    bool      // the last answer had a list (kept across restarts)
	fetched    time.Time // the last network answer
	used       time.Time
	retryAt    time.Time // after an empty answer: not asked again before (memory only)
}

type dirBatch struct {
	pks     []string
	done    chan struct{}
	started bool
}

// dirStore is where the lists are kept: the feed store (and, for the vault's
// own accounts, the outbox too).
type dirStore interface {
	load(ctx context.Context, pks []string) []*nostr.Event
	save(ctx context.Context, ev *nostr.Event) bool
	drop(ctx context.Context, ev *nostr.Event)
	each(ctx context.Context, fn func(*nostr.Event))
}

type relayDirectory struct {
	mu       sync.Mutex
	scope    string
	recs     map[string]*dirRecord
	inflight map[string]*dirBatch
	next     *dirBatch
	lastSwp  time.Time
	lastSave time.Time
	dirty    bool

	// Seams (tests replace them).
	now       func() time.Time
	after     func(time.Duration, func())
	fetch     func(ctx context.Context, relays []string, f nostr.Filter) relaysFetch
	readFrom  func() []string
	store     func() dirStore
	statePath func() string
	stateFs   func() afero.Fs
	canFetch  func() bool
	isOwner   func(pk string) bool
	broadcast func(*nostr.Event)

	saveMu      sync.Mutex     // held by the writer
	wroteSeq    uint64         // under saveMu
	saveSeq     uint64         // under mu
	saves       sync.WaitGroup // writers running (tests wait)
	captureOnce sync.Once
	captureCh   chan *nostr.Event
}

func newRelayDirectory() *relayDirectory {
	return &relayDirectory{
		now:       time.Now,
		after:     func(d time.Duration, f func()) { time.AfterFunc(d, f) },
		fetch:     fetchFromRelays,
		readFrom:  importSeedRelays,
		store:     func() dirStore { return feedDirStore{} },
		statePath: func() string { p, _ := filepath.Abs(directoryStateFile); return p },
		// In the browser the times live only as long as the page.
		stateFs: func() afero.Fs {
			if runtime.GOOS == "js" {
				return nil
			}
			return fs
		},
		// haven.wasm has no sockets: the web twin fetches and writes lists in.
		canFetch:  func() bool { return runtime.GOOS != "js" && pool != nil },
		isOwner:   func(pk string) bool { _, ok := whitelist()[pk]; return ok },
		broadcast: dirBroadcastOnFeed,
	}
}

// relayDir is the engine's one directory.
var relayDir = newRelayDirectory()

// dirRelays is the REQ's relay set: the owner's read relays, then the
// indexers, normalised, no duplicates, minus relays that refused us.
func (d *relayDirectory) dirRelays() []string {
	var out []string
	for _, r := range slices.Concat(d.readFrom(), directoryIndexers) {
		k, ok := outboxRelayKey(r)
		if !ok || slices.Contains(out, k) || relayBanned(k) {
			continue
		}
		out = append(out, k)
	}
	return out
}

// enterScope (d.mu held): a new vault folder starts a new directory.
func (d *relayDirectory) enterScope() {
	s := d.statePath()
	if d.recs != nil && s == d.scope {
		return
	}
	d.scope, d.recs, d.inflight, d.next, d.lastSwp, d.dirty = s, map[string]*dirRecord{}, map[string]*dirBatch{}, nil, time.Time{}, false
	d.loadState()
}

func (d *relayDirectory) rec(pk string) *dirRecord {
	r := d.recs[pk]
	if r == nil {
		r = &dirRecord{}
		d.recs[pk] = r
	}
	return r
}

// Get returns the lists of pks. A pubkey with no list known yet is fetched
// and waited for (until ctx ends); a stale one is returned at once and
// fetched again behind.
func (d *relayDirectory) Get(ctx context.Context, pks []string) map[string]RelayLists {
	d.loadFromStore(ctx, pks)
	wait := d.ask(pks, true)
	for _, b := range wait {
		select {
		case <-b.done:
		case <-ctx.Done():
		}
	}
	return d.Known(pks)
}

// Peek is Get without waiting: what is known now, with missing and stale
// pubkeys queued for the next batch. Reading /feed for lists calls this.
func (d *relayDirectory) Peek(pks []string) {
	d.ask(pks, false)
}

// Known returns what the directory holds now for pks (no network, no
// "used" mark). Pubkeys with no list known are left out.
func (d *relayDirectory) Known(pks []string) map[string]RelayLists {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.enterScope()
	out := map[string]RelayLists{}
	for _, pk := range pks {
		if r := d.recs[pk]; r != nil && (r.relays != nil || r.dm != nil) {
			out[pk] = parseRelayLists(pk, r.relays, r.dm)
		}
	}
	return out
}

// loadFromStore reads the stored lists of the pubkeys not read yet.
func (d *relayDirectory) loadFromStore(ctx context.Context, pks []string) {
	d.mu.Lock()
	d.enterScope()
	var need []string
	for _, pk := range pks {
		if r := d.recs[pk]; r == nil || !r.loaded {
			need = append(need, pk)
		}
	}
	d.mu.Unlock()
	if len(need) == 0 {
		return
	}
	var evs []*nostr.Event
	if st := d.store(); st != nil {
		evs = st.load(ctx, need)
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	for _, pk := range need {
		d.rec(pk).loaded = true
	}
	for _, ev := range evs {
		d.fileLocked(ev)
	}
}

// ask marks pks used and queues the missing and stale ones. It returns the
// batches the caller should wait for: those carrying a pubkey with no list
// known (only when wantWait).
func (d *relayDirectory) ask(pks []string, wantWait bool) []*dirBatch {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.enterScope()
	now := d.now()
	fetch := d.canFetch()
	var wait []*dirBatch
	for _, pk := range pks {
		r, known := d.recs[pk]
		if !known {
			r = d.rec(pk)
		}
		has := r.relays != nil || r.dm != nil || (!r.loaded && r.hasList)
		state := dirFreshness(now, known && !r.fetched.IsZero(), has, r.fetched, now)
		r.used, d.dirty = now, true
		if state == "fresh" || !fetch || now.Before(r.retryAt) {
			continue
		}
		b := d.inflight[pk]
		if b == nil {
			b = d.queueLocked(pk)
		}
		if wantWait && r.relays == nil && r.dm == nil && !slices.Contains(wait, b) {
			wait = append(wait, b)
		}
	}
	d.maybeSweepLocked(now)
	return wait
}

// queueLocked puts pk in the open batch window (vectors directory.batching):
// the window opens on the first ask and fires dirBatchWindow later; a full
// window (dirBatchMax) goes at once.
func (d *relayDirectory) queueLocked(pk string) *dirBatch {
	if d.next == nil {
		b := &dirBatch{done: make(chan struct{})}
		d.next = b
		d.after(dirBatchWindow, func() { d.launch(b) })
	}
	b := d.next
	b.pks = append(b.pks, pk)
	d.inflight[pk] = b
	if len(b.pks) >= dirBatchMax {
		d.next = nil
		d.startLocked(b)
	}
	return b
}

func (d *relayDirectory) launch(b *dirBatch) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.next == b {
		d.next = nil
	}
	d.startLocked(b)
}

func (d *relayDirectory) startLocked(b *dirBatch) {
	if b.started {
		return
	}
	b.started = true
	slices.Sort(b.pks)
	relays := d.dirRelays()
	go d.run(b, relays)
}

// run asks one batch's relay lists and files what comes back.
func (d *relayDirectory) run(b *dirBatch, relays []string) {
	defer close(b.done)
	ctx, cancel := context.WithTimeout(context.Background(), dirFetchTimeout)
	defer cancel()
	// What the store holds first, so a fetch that finds nothing doesn't
	// read as "no list" for a pubkey whose list is stored.
	d.loadFromStore(ctx, b.pks)
	var got relaysFetch
	if len(relays) > 0 {
		got = d.fetch(ctx, relays, nostr.Filter{Kinds: slices.Clone(directoryKinds), Authors: slices.Clone(b.pks), Limit: len(directoryKinds) * len(b.pks)})
	}
	evs := got.Events
	want := map[string]bool{}
	for _, pk := range b.pks {
		want[pk] = true
	}
	var fresh []*nostr.Event
	sent := map[string]bool{} // pubkeys a relay sent a list for this time
	d.mu.Lock()
	for _, ev := range evs {
		// The relay layer checks the signature, not that the id is the
		// event's hash (verifiedRelayEvent, Tron #1830).
		if ev == nil || !want[ev.PubKey] || !verifiedRelayEvent(ev) {
			continue
		}
		sent[ev.PubKey] = true
		if d.fileLocked(ev) {
			fresh = append(fresh, ev)
		}
	}
	now := d.now()
	// "No list" is recorded only when every relay asked said it sent
	// everything (EOSE) without hitting its own cap (Tron, PR 3512 and
	// #3516): offline, a relay failing, a CLOSED or a partial outage proves
	// nothing about the pubkeys nothing came for. Those are only held back for dirEmptyRetry
	// so a dead network isn't asked on every read.
	for _, pk := range b.pks {
		if d.inflight[pk] == b {
			delete(d.inflight, pk)
		}
		r := d.recs[pk]
		if r == nil {
			continue
		}
		switch {
		case sent[pk]:
			r.fetched, r.hasList = now, true
		case got.Complete:
			r.fetched, r.hasList = now, r.relays != nil || r.dm != nil
		default:
			// Nothing came back, or some relay didn't answer in full:
			// asked again after dirEmptyRetry, not on every read (Tron,
			// #3516: one dead directory relay made every Get refetch).
			r.retryAt = now.Add(dirEmptyRetry)
		}
	}
	d.dirty = true
	d.maybeSaveLocked(now)
	d.mu.Unlock()
	d.persist(fresh)
}

// fileLocked keeps ev if it is a valid list newer than the one held.
// Returns whether it replaced it.
func (d *relayDirectory) fileLocked(ev *nostr.Event) bool {
	if ev == nil || !isDirectoryKind(ev.Kind) || ev.PubKey == "" {
		return false
	}
	if ev.CreatedAt.Time().After(d.now().Add(maxFutureSkew)) {
		return false
	}
	r := d.rec(ev.PubKey)
	slot := &r.relays
	if ev.Kind == kindDMRelayList {
		slot = &r.dm
	}
	if *slot != nil && (*slot).ID == ev.ID {
		return false
	}
	if !newerReplaceable(ev, *slot) {
		return false
	}
	*slot = ev
	r.hasList = true
	return true
}

// persist stores lists the directory took from the network or a socket and
// tells live /feed readers.
func (d *relayDirectory) persist(evs []*nostr.Event) {
	if len(evs) == 0 {
		return
	}
	st := d.store()
	if st == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), dirFetchTimeout)
	defer cancel()
	for _, ev := range evs {
		if st.save(ctx, ev) && d.broadcast != nil {
			d.broadcast(ev)
		}
	}
}

// Capture files a list that arrived on any engine socket. It never blocks
// the socket: a full queue drops the list (the next ask fetches it).
func (d *relayDirectory) Capture(ev *nostr.Event) {
	if ev == nil || !isDirectoryKind(ev.Kind) {
		return
	}
	d.captureOnce.Do(func() {
		d.captureCh = make(chan *nostr.Event, dirCaptureBuffer)
		go d.captureLoop()
	})
	cp := *ev
	select {
	case d.captureCh <- &cp:
	default:
	}
}

func (d *relayDirectory) captureLoop() {
	for ev := range d.captureCh {
		if !verifiedRelayEvent(ev) {
			continue
		}
		d.mu.Lock()
		d.enterScope()
		newer := d.fileLocked(ev)
		if newer {
			d.recs[ev.PubKey].used, d.dirty = d.now(), true
		}
		d.mu.Unlock()
		if newer {
			d.persist([]*nostr.Event{ev})
		}
	}
}

// noteStored files a list a client wrote to /feed or the owner published
// (khatru verified and stored it already).
func (d *relayDirectory) noteStored(ev *nostr.Event) {
	if ev == nil || !isDirectoryKind(ev.Kind) {
		return
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	d.enterScope()
	d.fileLocked(ev)
	d.recs[ev.PubKey].used, d.dirty = d.now(), true
}

// ── sweep: drop what went unused for 24 h ───────────────────────────────

func (d *relayDirectory) maybeSweepLocked(now time.Time) {
	if !d.lastSwp.IsZero() && now.Sub(d.lastSwp) < dirSweepEvery {
		return
	}
	d.lastSwp = now
	go d.sweep()
}

// sweep drops from the Vault every list whose pubkey went unused for more
// than dirKeepAfterUse, and forgets it. A stored list with no use on record
// (written before this ran) counts as used now. The vault's accounts stay.
func (d *relayDirectory) sweep() {
	st := d.store()
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	var drop []*nostr.Event
	if st != nil {
		var seen []*nostr.Event
		st.each(ctx, func(ev *nostr.Event) { seen = append(seen, ev) })
		d.mu.Lock()
		d.enterScope()
		now := d.now()
		for _, ev := range seen {
			if d.isOwner(ev.PubKey) {
				continue
			}
			r := d.rec(ev.PubKey)
			if r.used.IsZero() {
				r.used, d.dirty = now, true
				continue
			}
			if dirFreshness(now, true, true, r.fetched, r.used) == "evict" {
				drop = append(drop, ev)
			}
		}
		d.mu.Unlock()
		for _, ev := range drop {
			st.drop(ctx, ev)
		}
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	now := d.now()
	for pk, r := range d.recs {
		if d.inflight[pk] == nil && !r.used.IsZero() && now.Sub(r.used) > dirKeepAfterUse && !d.isOwner(pk) {
			delete(d.recs, pk)
			d.dirty = true
		}
	}
	d.lastSave = time.Time{}
	d.maybeSaveLocked(now)
}

// ── saved times ─────────────────────────────────────────────────────────

type dirSavedTimes struct {
	Fetched int64 `json:"f,omitempty"` // unix seconds
	Used    int64 `json:"u,omitempty"`
	HasList bool  `json:"l,omitempty"`
}

func (d *relayDirectory) loadState() {
	afs := d.stateFs()
	if afs == nil || d.scope == "" {
		return
	}
	raw, err := afero.ReadFile(afs, d.scope)
	if err != nil {
		return
	}
	var saved map[string]dirSavedTimes
	if err := json.Unmarshal(raw, &saved); err != nil {
		slog.Warn("relay directory: unreadable saved times, starting fresh", "error", err)
		return
	}
	for pk, t := range saved {
		r := d.rec(pk)
		if t.Fetched > 0 {
			r.fetched = time.Unix(t.Fetched, 0)
		}
		if t.Used > 0 {
			r.used = time.Unix(t.Used, 0)
		}
		r.hasList = t.HasList
	}
	d.lastSave = d.now()
}

// maybeSaveLocked writes the times at most every dirSaveEvery.
func (d *relayDirectory) maybeSaveLocked(now time.Time) {
	if !d.dirty || (!d.lastSave.IsZero() && now.Sub(d.lastSave) < dirSaveEvery) {
		return
	}
	afs := d.stateFs()
	if afs == nil || d.scope == "" {
		return
	}
	saved := make(map[string]dirSavedTimes, len(d.recs))
	for pk, r := range d.recs {
		t := dirSavedTimes{HasList: r.hasList}
		if !r.fetched.IsZero() {
			t.Fetched = r.fetched.Unix()
		}
		if !r.used.IsZero() {
			t.Used = r.used.Unix()
		}
		saved[pk] = t
	}
	raw, err := json.Marshal(saved)
	if err != nil {
		return
	}
	d.lastSave, d.dirty = now, false
	d.saveSeq++
	path, seq := d.scope, d.saveSeq
	d.saves.Add(1)
	go func() {
		defer d.saves.Done()
		// One writer at a time (two on the same .tmp could rename a
		// half-written file), and never an older snapshot over a newer one.
		d.saveMu.Lock()
		defer d.saveMu.Unlock()
		if seq < d.wroteSeq {
			return
		}
		d.wroteSeq = seq
		_ = afs.MkdirAll(filepath.Dir(path), 0o755)
		tmp := path + ".tmp"
		if err := afero.WriteFile(afs, tmp, raw, 0o600); err != nil {
			slog.Warn("relay directory: could not save times", "error", err)
			return
		}
		if err := afs.Rename(tmp, path); err != nil {
			_ = afs.Remove(tmp)
		}
	}()
}

// ── the real store, fetcher and broadcaster ─────────────────────────────

// feedDirStore keeps the lists in the feed store. The vault's own accounts'
// lists are also read from the outbox, where they are published.
type feedDirStore struct{}

func (feedDirStore) load(ctx context.Context, pks []string) []*nostr.Event {
	var out []*nostr.Event
	var owners []string
	for _, pk := range pks {
		if _, ok := whitelist()[pk]; ok {
			owners = append(owners, pk)
		}
	}
	read := func(db DBBackend, authors []string) {
		if db == nil || len(authors) == 0 {
			return
		}
		wdb := eventstore.RelayWrapper{Store: db}
		for chunk := range slices.Chunk(authors, dirBatchMax) {
			evs, err := wdb.QuerySync(ctx, nostr.Filter{Kinds: slices.Clone(directoryKinds), Authors: chunk, Limit: 4 * len(chunk)})
			if err == nil {
				out = append(out, evs...)
			}
		}
	}
	read(feedDB, pks)
	read(outboxDB, owners)
	return out
}

func (feedDirStore) save(ctx context.Context, ev *nostr.Event) bool {
	if feedDB == nil {
		return false
	}
	// Publish replaces an older copy and refuses an older one.
	return eventstore.RelayWrapper{Store: feedDB}.Publish(ctx, *ev) == nil
}

func (feedDirStore) drop(ctx context.Context, ev *nostr.Event) {
	if feedDB != nil {
		_ = feedDB.DeleteEvent(ctx, ev)
	}
}

// each walks the stored lists newest first, a page at a time.
func (feedDirStore) each(ctx context.Context, fn func(*nostr.Event)) {
	if feedDB == nil {
		return
	}
	wdb := eventstore.RelayWrapper{Store: feedDB}
	seen := map[string]bool{}
	var until *nostr.Timestamp
	for range 200 {
		evs, err := wdb.QuerySync(ctx, nostr.Filter{Kinds: slices.Clone(directoryKinds), Until: until, Limit: 500})
		if err != nil || len(evs) == 0 {
			return
		}
		oldest, fresh := evs[0].CreatedAt, 0
		for _, ev := range evs {
			oldest = min(oldest, ev.CreatedAt)
			if !seen[ev.ID] {
				seen[ev.ID] = true
				fresh++
				fn(ev)
			}
		}
		if len(evs) < 500 {
			return
		}
		if fresh == 0 {
			// A full page from one second: step past it.
			o := oldest - 1
			until = &o
			continue
		}
		u := oldest
		until = &u
	}
}

func dirBroadcastOnFeed(ev *nostr.Event) {
	if feedRelay != nil {
		feedRelay.BroadcastEvent(ev)
	}
}

// relayDirectoryCapture is the pool option that files every relay list any
// engine socket receives (enginePoolRelayOptions).
func relayDirectoryCapture() nostr.PoolOption {
	return nostr.WithEventMiddleware(func(re nostr.RelayEvent) {
		if re.Event != nil && isDirectoryKind(re.Event.Kind) {
			relayDir.Capture(re.Event)
		}
	})
}

// poolOptions applies several pool options as one.
type poolOptions []nostr.PoolOption

func (o poolOptions) ApplyPoolOption(p *nostr.SimplePool) {
	for _, opt := range o {
		opt.ApplyPoolOption(p)
	}
}
