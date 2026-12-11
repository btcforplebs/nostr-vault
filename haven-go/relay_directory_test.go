package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"sort"
	"sync"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// The shared contract (docs/relay-loading/README.md): loaded from the repo,
// never copied.
type relayLoadingVectors struct {
	Normalize []struct {
		In  string  `json:"in"`
		Out *string `json:"out"`
	} `json:"normalize"`
	Directory struct {
		Parse []struct {
			Name   string `json:"name"`
			Events []struct {
				ID        string     `json:"id"`
				Pubkey    string     `json:"pubkey"`
				Kind      int        `json:"kind"`
				CreatedAt int64      `json:"created_at"`
				Tags      nostr.Tags `json:"tags"`
			} `json:"events"`
			Want map[string]struct {
				Write *[]string `json:"write"`
				Read  *[]string `json:"read"`
				DM    *[]string `json:"dm"`
			} `json:"want"`
		} `json:"parse"`
		Freshness []struct {
			Name  string `json:"name"`
			Now   int64  `json:"now"`
			Entry *struct {
				Status    string `json:"status"`
				FetchedAt int64  `json:"fetched_at"`
				LastUsed  int64  `json:"last_used"`
			} `json:"entry"`
			Want string `json:"want"`
		} `json:"freshness"`
		Batching []struct {
			Name     string   `json:"name"`
			OwnRead  []string `json:"own_read"`
			Fresh    []string `json:"fresh"`
			InFlight []string `json:"in_flight"`
			Asks     []struct {
				TMs      int64    `json:"t_ms"`
				Pubkeys  []string `json:"pubkeys"`
				Generate *struct {
					Prefix string `json:"prefix"`
					Count  int    `json:"count"`
					Pad    int    `json:"pad"`
				} `json:"generate"`
			} `json:"asks"`
			Want []struct {
				AtMs    int64    `json:"at_ms"`
				Authors []string `json:"authors"`
				Kinds   []int    `json:"kinds"`
				Relays  []string `json:"relays"`
			} `json:"want"`
			WantSplit       []int  `json:"want_split"`
			WantFirstAuthor string `json:"want_first_author"`
			WantLastAuthor  string `json:"want_last_author"`
		} `json:"batching"`
	} `json:"directory"`
}

func loadRelayLoadingVectors(t *testing.T) relayLoadingVectors {
	t.Helper()
	raw, err := os.ReadFile("../docs/relay-loading/vectors.json")
	if err != nil {
		t.Fatalf("vectors: %v", err)
	}
	var v relayLoadingVectors
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatalf("vectors: %v", err)
	}
	return v
}

// ── test seams ──────────────────────────────────────────────────────────

type memDirStore struct {
	mu  sync.Mutex
	evs map[string]*nostr.Event // id → event
}

func newMemDirStore() *memDirStore { return &memDirStore{evs: map[string]*nostr.Event{}} }

func (m *memDirStore) load(_ context.Context, pks []string) []*nostr.Event {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []*nostr.Event
	for _, ev := range m.evs {
		if slices.Contains(pks, ev.PubKey) {
			out = append(out, ev)
		}
	}
	return out
}

func (m *memDirStore) save(_ context.Context, ev *nostr.Event) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	for id, old := range m.evs {
		if old.PubKey == ev.PubKey && old.Kind == ev.Kind {
			if !newerReplaceable(ev, old) {
				return false
			}
			delete(m.evs, id)
		}
	}
	m.evs[ev.ID] = ev
	return true
}

func (m *memDirStore) drop(_ context.Context, ev *nostr.Event) {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.evs, ev.ID)
}

func (m *memDirStore) each(_ context.Context, fn func(*nostr.Event)) {
	m.mu.Lock()
	evs := make([]*nostr.Event, 0, len(m.evs))
	for _, ev := range m.evs {
		evs = append(evs, ev)
	}
	m.mu.Unlock()
	for _, ev := range evs {
		fn(ev)
	}
}

func (m *memDirStore) count() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.evs)
}

type fetchCall struct {
	at      time.Time
	authors []string
	kinds   []int
	relays  []string
}

// testDirectory: a directory on a fake clock, a memory store and a fetcher
// that answers from `remote`. Timers fire at once unless manual.
type testDir struct {
	*relayDirectory
	mu     sync.Mutex
	clock  time.Time
	calls  []fetchCall
	remote map[string][]*nostr.Event // pubkey → events a relay holds
	store  *memDirStore
	fs     afero.Fs
	owners map[string]bool
	path   string
	// offline: every relay fails (no EOSE). partial: a relay answers some
	// but none sends EOSE.
	offline bool
}

func newTestDir(t *testing.T, fsys afero.Fs) *testDir {
	t.Helper()
	td := &testDir{clock: time.Unix(1_800_000_000, 0), remote: map[string][]*nostr.Event{}, store: newMemDirStore(), fs: fsys, owners: map[string]bool{}}
	if td.fs == nil {
		td.fs = afero.NewMemMapFs()
	}
	d := newRelayDirectory()
	d.now = td.now
	d.after = func(_ time.Duration, f func()) { go f() }
	d.readFrom = func() []string { return []string{"wss://own.example"} }
	td.path = "/vault/db/relay_directory.json"
	d.store = func() dirStore { td.mu.Lock(); defer td.mu.Unlock(); return td.store }
	d.statePath = func() string { td.mu.Lock(); defer td.mu.Unlock(); return td.path }
	d.stateFs = func() afero.Fs { return td.fs }
	d.canFetch = func() bool { return true }
	d.isOwner = func(pk string) bool { td.mu.Lock(); defer td.mu.Unlock(); return td.owners[pk] }
	d.broadcast = nil
	d.fetch = func(_ context.Context, relays []string, f nostr.Filter) relaysFetch {
		td.mu.Lock()
		defer td.mu.Unlock()
		td.calls = append(td.calls, fetchCall{at: td.clock, authors: f.Authors, kinds: f.Kinds, relays: relays})
		var out []*nostr.Event
		for _, a := range f.Authors {
			out = append(out, td.remote[a]...)
		}
		if td.offline {
			return relaysFetch{Events: out}
		}
		return relaysFetch{Events: out, Answered: true, Complete: len(out) < relayDefaultCap}
	}
	td.relayDirectory = d
	return td
}

func (td *testDir) now() time.Time {
	td.mu.Lock()
	defer td.mu.Unlock()
	return td.clock
}

func (td *testDir) advance(d time.Duration) {
	td.mu.Lock()
	td.clock = td.clock.Add(d)
	td.mu.Unlock()
}

func (td *testDir) fetches() []fetchCall {
	td.mu.Lock()
	defer td.mu.Unlock()
	return slices.Clone(td.calls)
}

func dirSignedList(t *testing.T, sk string, kind int, at int64, tags nostr.Tags) *nostr.Event {
	t.Helper()
	ev := &nostr.Event{Kind: kind, CreatedAt: nostr.Timestamp(at), Tags: tags}
	if err := ev.Sign(sk); err != nil {
		t.Fatal(err)
	}
	return ev
}

// ── vectors ─────────────────────────────────────────────────────────────

func TestRelayDirectoryVectorsNormalize(t *testing.T) {
	v := loadRelayLoadingVectors(t)
	if len(v.Normalize) == 0 {
		t.Fatal("no normalize vectors")
	}
	for _, c := range v.Normalize {
		got, ok := outboxRelayKey(c.In)
		if c.Out == nil {
			if ok {
				t.Errorf("%q: got %q, want unusable", c.In, got)
			}
			continue
		}
		if !ok || got != *c.Out {
			t.Errorf("%q: got %q/%v, want %q", c.In, got, ok, *c.Out)
		}
	}
}

func TestRelayDirectoryVectorsParse(t *testing.T) {
	v := loadRelayLoadingVectors(t)
	for _, c := range v.Directory.Parse {
		t.Run(c.Name, func(t *testing.T) {
			// Filed in both orders: the result must not depend on arrival.
			for _, reverse := range []bool{false, true} {
				td := newTestDir(t, nil)
				evs := c.Events
				if reverse {
					evs = slices.Clone(evs)
					slices.Reverse(evs)
				}
				td.mu.Lock()
				td.clock = time.Unix(1_000_000, 0)
				td.mu.Unlock()
				td.relayDirectory.mu.Lock()
				td.enterScope()
				var pks []string
				for _, e := range evs {
					td.fileLocked(&nostr.Event{ID: e.ID, PubKey: e.Pubkey, Kind: e.Kind, CreatedAt: nostr.Timestamp(e.CreatedAt), Tags: e.Tags})
					if !slices.Contains(pks, e.Pubkey) {
						pks = append(pks, e.Pubkey)
					}
				}
				td.relayDirectory.mu.Unlock()
				got := td.Known(pks)
				for pk, want := range c.Want {
					l := got[pk]
					check := func(what string, g []string, w *[]string) {
						if w == nil {
							if g != nil {
								t.Errorf("reverse=%v %s %s: got %v, want null", reverse, pk, what, g)
							}
							return
						}
						if g == nil || !slices.Equal(g, *w) {
							t.Errorf("reverse=%v %s %s: got %#v, want %#v", reverse, pk, what, g, *w)
						}
					}
					check("write", l.Write, want.Write)
					check("read", l.Read, want.Read)
					check("dm", l.DM, want.DM)
				}
			}
		})
	}
}

func TestRelayDirectoryVectorsFreshness(t *testing.T) {
	v := loadRelayLoadingVectors(t)
	ms := func(x int64) time.Time { return time.UnixMilli(x) }
	for _, c := range v.Directory.Freshness {
		var got string
		if c.Entry == nil {
			got = dirFreshness(ms(c.Now), false, false, time.Time{}, time.Time{})
		} else {
			got = dirFreshness(ms(c.Now), true, c.Entry.Status == "list", ms(c.Entry.FetchedAt), ms(c.Entry.LastUsed))
		}
		if got != c.Want {
			t.Errorf("%s: got %s, want %s", c.Name, got, c.Want)
		}
	}
}

// TestRelayDirectoryVectorsBatching drives the asks on a manual clock: timers
// fire only when the test reaches their time.
func TestRelayDirectoryVectorsBatching(t *testing.T) {
	v := loadRelayLoadingVectors(t)
	for _, c := range v.Directory.Batching {
		t.Run(c.Name, func(t *testing.T) {
			td := newTestDir(t, nil)
			start := td.now()
			type timer struct {
				due time.Time
				f   func()
			}
			var tmu sync.Mutex
			var timers []timer
			td.after = func(d time.Duration, f func()) {
				tmu.Lock()
				timers = append(timers, timer{td.now().Add(d), f})
				tmu.Unlock()
			}
			td.readFrom = func() []string { return c.OwnRead }
			td.relayDirectory.mu.Lock()
			td.enterScope()
			for _, pk := range c.Fresh {
				r := td.rec(pk)
				r.fetched, r.hasList, r.loaded = start, true, true
				r.relays = &nostr.Event{ID: "x" + pk, PubKey: pk, Kind: 10002}
			}
			held := &dirBatch{done: make(chan struct{}), started: true}
			for _, pk := range c.InFlight {
				td.inflight[pk] = held
			}
			td.relayDirectory.mu.Unlock()

			waitCalls := func(n int) {
				deadline := time.Now().Add(5 * time.Second)
				for len(td.fetches()) < n {
					if time.Now().After(deadline) {
						t.Fatalf("waited for %d fetches, have %d", n, len(td.fetches()))
					}
					time.Sleep(2 * time.Millisecond)
				}
			}
			fireDue := func(until time.Time) {
				for {
					tmu.Lock()
					sort.Slice(timers, func(i, j int) bool { return timers[i].due.Before(timers[j].due) })
					if len(timers) == 0 || timers[0].due.After(until) {
						tmu.Unlock()
						return
					}
					tm := timers[0]
					timers = timers[1:]
					tmu.Unlock()
					td.mu.Lock()
					td.clock = tm.due
					td.mu.Unlock()
					n := len(td.fetches())
					tm.f()
					// A window that already went out full fires no REQ.
					deadline := time.Now().Add(200 * time.Millisecond)
					for len(td.fetches()) == n && time.Now().Before(deadline) {
						time.Sleep(2 * time.Millisecond)
					}
				}
			}
			for _, a := range c.Asks {
				at := start.Add(time.Duration(a.TMs) * time.Millisecond)
				fireDue(at)
				td.mu.Lock()
				td.clock = at
				td.mu.Unlock()
				pks := a.Pubkeys
				if g := a.Generate; g != nil {
					for i := range g.Count {
						pks = append(pks, fmt.Sprintf("%s%0*d", g.Prefix, g.Pad, i))
					}
				}
				td.Peek(pks)
			}
			fireDue(start.Add(time.Hour))

			calls := td.fetches()
			if c.WantSplit != nil {
				// Full windows go out at once, side by side: order by first author.
				waitCalls(len(c.WantSplit))
				calls = td.fetches()
				sort.Slice(calls, func(i, j int) bool { return calls[i].authors[0] < calls[j].authors[0] })
				if len(calls) != len(c.WantSplit) {
					t.Fatalf("got %d REQs, want %d", len(calls), len(c.WantSplit))
				}
				var all []string
				for i, call := range calls {
					if len(call.authors) != c.WantSplit[i] {
						t.Errorf("REQ %d: %d authors, want %d", i, len(call.authors), c.WantSplit[i])
					}
					if !slices.IsSorted(call.authors) {
						t.Errorf("REQ %d: authors not sorted", i)
					}
					all = append(all, call.authors...)
				}
				if all[0] != c.WantFirstAuthor || all[len(all)-1] != c.WantLastAuthor {
					t.Errorf("first/last %s/%s, want %s/%s", all[0], all[len(all)-1], c.WantFirstAuthor, c.WantLastAuthor)
				}
				return
			}
			if len(calls) != len(c.Want) {
				t.Fatalf("got %d REQs %+v, want %d", len(calls), calls, len(c.Want))
			}
			for i, w := range c.Want {
				g := calls[i]
				if at := g.at.Sub(start).Milliseconds(); at != w.AtMs {
					t.Errorf("REQ %d at %d ms, want %d", i, at, w.AtMs)
				}
				if !slices.Equal(g.authors, w.Authors) || !slices.Equal(g.kinds, w.Kinds) || !slices.Equal(g.relays, w.Relays) {
					t.Errorf("REQ %d: got %v %v %v, want %v %v %v", i, g.authors, g.kinds, g.relays, w.Authors, w.Kinds, w.Relays)
				}
			}
		})
	}
}

// ── behaviour ───────────────────────────────────────────────────────────

func TestRelayDirectoryGetWaitsForMissingAndStores(t *testing.T) {
	td := newTestDir(t, nil)
	sk := nostr.GeneratePrivateKey()
	ev := dirSignedList(t, sk, 10002, td.now().Unix()-60, nostr.Tags{{"r", "wss://a.example"}})
	td.remote[ev.PubKey] = []*nostr.Event{ev}

	got := td.Get(context.Background(), []string{ev.PubKey, "nolist"})
	if l := got[ev.PubKey]; !slices.Equal(l.Write, []string{"wss://a.example"}) {
		t.Fatalf("lists: %+v", got)
	}
	if _, ok := got["nolist"]; ok {
		t.Fatal("a pubkey with no list must be left out")
	}
	if td.store.count() != 1 {
		t.Fatalf("stored %d, want 1", td.store.count())
	}
	// Fresh now (list 24 h, no list 1 h): no second fetch.
	td.advance(59 * time.Minute)
	td.Get(context.Background(), []string{ev.PubKey, "nolist"})
	if n := len(td.fetches()); n != 1 {
		t.Fatalf("fetches %d, want 1", n)
	}
	// After an hour "no list" is asked again, the list is not.
	td.advance(2 * time.Minute)
	td.Get(context.Background(), []string{ev.PubKey, "nolist"})
	calls := td.fetches()
	if len(calls) != 2 || !slices.Equal(calls[1].authors, []string{"nolist"}) {
		t.Fatalf("calls %+v", calls)
	}
}

func TestRelayDirectoryInFlightShared(t *testing.T) {
	td := newTestDir(t, nil)
	release := make(chan struct{})
	inner := td.fetch
	td.fetch = func(ctx context.Context, r []string, f nostr.Filter) relaysFetch {
		<-release
		return inner(ctx, r, f)
	}
	var wg sync.WaitGroup
	for range 5 {
		wg.Add(1)
		go func() { defer wg.Done(); td.Get(context.Background(), []string{"p1"}) }()
	}
	time.Sleep(50 * time.Millisecond)
	close(release)
	wg.Wait()
	if n := len(td.fetches()); n != 1 {
		t.Fatalf("five asks for one pubkey made %d fetches, want 1", n)
	}
}

func TestRelayDirectoryStaleServedThenRefetched(t *testing.T) {
	td := newTestDir(t, nil)
	sk := nostr.GeneratePrivateKey()
	old := dirSignedList(t, sk, 10002, td.now().Unix()-3600, nostr.Tags{{"r", "wss://old.example"}})
	td.store.save(context.Background(), old)
	// Fetched 25 h ago (saved times), so stale.
	td.relayDirectory.mu.Lock()
	td.enterScope()
	r := td.rec(old.PubKey)
	r.fetched, r.hasList = td.now().Add(-25*time.Hour), true
	td.relayDirectory.mu.Unlock()

	release := make(chan struct{})
	newer := dirSignedList(t, sk, 10002, td.now().Unix(), nostr.Tags{{"r", "wss://new.example"}})
	td.remote[old.PubKey] = []*nostr.Event{newer}
	inner := td.fetch
	td.fetch = func(ctx context.Context, rl []string, f nostr.Filter) relaysFetch {
		<-release
		return inner(ctx, rl, f)
	}
	got := td.Get(context.Background(), []string{old.PubKey}) // must not wait
	if l := got[old.PubKey]; !slices.Equal(l.Write, []string{"wss://old.example"}) {
		t.Fatalf("stale list not served at once: %+v", got)
	}
	close(release)
	deadline := time.Now().Add(5 * time.Second)
	for {
		if l := td.Known([]string{old.PubKey})[old.PubKey]; slices.Equal(l.Write, []string{"wss://new.example"}) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("refetch behind never filed the newer list")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestRelayDirectoryCaptureVerifiesAndKeepsNewest(t *testing.T) {
	td := newTestDir(t, nil)
	sk := nostr.GeneratePrivateKey()
	newer := dirSignedList(t, sk, 10050, 200, nostr.Tags{{"relay", "wss://dm2.example"}})
	older := dirSignedList(t, sk, 10050, 100, nostr.Tags{{"relay", "wss://dm1.example"}})
	forged := *dirSignedList(t, sk, 10050, 300, nostr.Tags{{"relay", "wss://evil.example"}})
	forged.Tags = nostr.Tags{{"relay", "wss://evil2.example"}} // signature no longer matches

	td.Capture(newer)
	td.Capture(older)
	td.Capture(&forged)
	td.Capture(&nostr.Event{Kind: 1}) // not a list: ignored
	deadline := time.Now().Add(5 * time.Second)
	for td.store.count() < 1 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	time.Sleep(50 * time.Millisecond)
	l := td.Known([]string{newer.PubKey})[newer.PubKey]
	if !slices.Equal(l.DM, []string{"wss://dm2.example"}) {
		t.Fatalf("dm relays %v", l.DM)
	}
	if td.store.count() != 1 {
		t.Fatalf("stored %d", td.store.count())
	}
}

func TestRelayDirectorySweepDropsUnusedKeepsOwners(t *testing.T) {
	fsys := afero.NewMemMapFs()
	td := newTestDir(t, fsys)
	skA, skO := nostr.GeneratePrivateKey(), nostr.GeneratePrivateKey()
	a := dirSignedList(t, skA, 10002, 100, nostr.Tags{{"r", "wss://a.example"}})
	o := dirSignedList(t, skO, 10002, 100, nostr.Tags{{"r", "wss://o.example"}})
	td.store.save(context.Background(), a)
	td.store.save(context.Background(), o)
	td.owners[o.PubKey] = true

	// First sweep: stored with no use on record → counted as used now.
	td.sweep()
	if td.store.count() != 2 {
		t.Fatalf("first sweep dropped lists: %d left", td.store.count())
	}
	td.advance(dirKeepAfterUse + time.Minute)
	td.sweep()
	if td.store.count() != 1 || td.store.load(context.Background(), []string{o.PubKey}) == nil {
		t.Fatalf("after 24 h unused: %d left, want only the owner's", td.store.count())
	}
	if _, ok := td.Known([]string{a.PubKey})[a.PubKey]; ok {
		t.Fatal("dropped pubkey still in memory")
	}
}

func TestRelayDirectoryTimesSurviveRestartAndScope(t *testing.T) {
	fsys := afero.NewMemMapFs()
	td := newTestDir(t, fsys)
	sk := nostr.GeneratePrivateKey()
	ev := dirSignedList(t, sk, 10002, td.now().Unix(), nostr.Tags{{"r", "wss://a.example"}})
	td.remote[ev.PubKey] = []*nostr.Event{ev}
	td.Get(context.Background(), []string{ev.PubKey})
	// Force the save now and let its writer run.
	td.relayDirectory.mu.Lock()
	td.lastSave = time.Time{}
	td.dirty = true
	td.maybeSaveLocked(td.now())
	td.relayDirectory.mu.Unlock()
	td.saves.Wait()
	if ok, _ := afero.Exists(fsys, "/vault/db/relay_directory.json"); !ok {
		t.Fatal("times never saved")
	}

	// A restart: a new directory on the same folder and store.
	td2 := newTestDir(t, fsys)
	td2.mu.Lock()
	td2.store = td.store
	td2.clock = td.now().Add(time.Hour)
	td2.mu.Unlock()
	got := td2.Get(context.Background(), []string{ev.PubKey})
	if len(td2.fetches()) != 0 {
		t.Fatal("a list fetched an hour ago was fetched again after a restart")
	}
	if !got[ev.PubKey].HasList() {
		t.Fatal("stored list not served after restart")
	}

	// Another account's folder: a new directory.
	td2.mu.Lock()
	td2.path, td2.store = "/other/db/relay_directory.json", newMemDirStore()
	td2.mu.Unlock()
	td2.Get(context.Background(), []string{ev.PubKey})
	if len(td2.fetches()) != 1 {
		t.Fatalf("an account switch did not start a new directory: %d fetches", len(td2.fetches()))
	}
}

func TestRelayDirectoryNoFetchWhenOff(t *testing.T) {
	td := newTestDir(t, nil)
	td.canFetch = func() bool { return false } // haven.wasm
	td.Get(context.Background(), []string{"p"})
	if len(td.fetches()) != 0 {
		t.Fatal("fetched with fetching off")
	}
}

func TestRelayDirectoryRelaysNormalisedNoLocal(t *testing.T) {
	td := newTestDir(t, nil)
	td.readFrom = func() []string {
		return []string{"wss://Own.example/", "ws://127.0.0.1:4869", "wss://purplepag.es", "wss://box.fips"}
	}
	got := td.dirRelays()
	want := []string{"wss://own.example", "wss://purplepag.es", "wss://user.kindpag.es"}
	if !slices.Equal(got, want) {
		t.Fatalf("relays %v, want %v", got, want)
	}
}

// ── routes ──────────────────────────────────────────────────────────────

func TestDirectoryKindsOnlyWhenAsked(t *testing.T) {
	evs := []*nostr.Event{{ID: "n", Kind: 1}, {ID: "l", Kind: 10002}, {ID: "d", Kind: 10050}}
	q := func(context.Context, nostr.Filter) (chan *nostr.Event, error) {
		ch := make(chan *nostr.Event, len(evs))
		for _, e := range evs {
			ch <- e
		}
		close(ch)
		return ch, nil
	}
	read := func(f nostr.Filter) []string {
		ch, _ := directoryKindsOnlyWhenAsked(q)(context.Background(), f)
		var ids []string
		for e := range ch {
			ids = append(ids, e.ID)
		}
		return ids
	}
	if got := read(nostr.Filter{Authors: []string{"x"}}); !slices.Equal(got, []string{"n"}) {
		t.Errorf("kind-less read got %v, want notes only", got)
	}
	if got := read(nostr.Filter{Kinds: []int{10002, 10050}}); len(got) != 3 {
		t.Errorf("list read got %v", got)
	}
}

func TestOnlyFeedKindsTakesRelayLists(t *testing.T) {
	for _, k := range directoryKinds {
		if reject, msg := OnlyFeedKinds(context.Background(), &nostr.Event{Kind: k}); reject {
			t.Errorf("kind %d refused: %s", k, msg)
		}
	}
	if reject, _ := OnlyFeedKinds(context.Background(), &nostr.Event{Kind: 10000}); !reject {
		t.Error("kind 10000 taken")
	}
}

func TestRelayDirectoryCappedAnswerIsNotNoList(t *testing.T) {
	td := newTestDir(t, nil)
	pks := []string{"cutoff"} // in the first, full window
	var lists []*nostr.Event
	for i := range dirBatchMax - 1 {
		sk := nostr.GeneratePrivateKey()
		ev := dirSignedList(t, sk, 10002, 100, nostr.Tags{{"r", "wss://a.example"}})
		lists = append(lists, ev)
		pks = append(pks, ev.PubKey)
		_ = i
	}
	// The relay answers its cap of 500 events and leaves "cutoff" out.
	td.fetch = func(_ context.Context, _ []string, f nostr.Filter) relaysFetch {
		td.mu.Lock()
		td.calls = append(td.calls, fetchCall{authors: f.Authors})
		td.mu.Unlock()
		if f.Limit != len(f.Authors)*2 {
			t.Errorf("limit %d for %d authors", f.Limit, len(f.Authors))
		}
		if len(f.Authors) > 1 {
			// 499 lists plus one copy: 500 events, the relay's cap.
			return relaysFetch{Events: append(slices.Clone(lists), lists[0]), Answered: true}
		}
		return relaysFetch{Answered: true, Complete: true}
	}
	td.Get(context.Background(), pks)
	n := len(td.fetches())
	// Not complete: held back dirEmptyRetry, then asked again.
	td.Get(context.Background(), []string{"cutoff"})
	if len(td.fetches()) != n {
		t.Fatal("a pubkey from an incomplete answer was asked again at once")
	}
	td.advance(dirEmptyRetry + time.Second)
	td.Get(context.Background(), []string{"cutoff"})
	if len(td.fetches()) != n+1 {
		t.Fatal("a pubkey cut off by a capped answer was taken as no list")
	}
}

// One directory relay down: listless pubkeys are not fetched on every read
// (Tron, #3516).
func TestRelayDirectoryIncompleteAnswerHoldsBack(t *testing.T) {
	td := newTestDir(t, nil)
	td.fetch = func(_ context.Context, _ []string, f nostr.Filter) relaysFetch {
		td.mu.Lock()
		td.calls = append(td.calls, fetchCall{authors: f.Authors})
		td.mu.Unlock()
		return relaysFetch{Answered: true}
	}
	pks := []string{"p1", "p2", "p3"}
	for range 10 {
		td.Get(context.Background(), pks)
	}
	if n := len(td.fetches()); n != 1 {
		t.Fatalf("%d fetches for 10 reads, want 1", n)
	}
}

// An empty answer (offline, every relay failed) is not "no list" (Tron,
// PR 3512): once the network is back, the list is fetched.
func TestRelayDirectoryEmptyAnswerIsNotNoList(t *testing.T) {
	td := newTestDir(t, nil)
	sk := nostr.GeneratePrivateKey()
	ev := dirSignedList(t, sk, 10002, 100, nostr.Tags{{"r", "wss://a.example"}})
	stale := dirSignedList(t, sk, 10050, 50, nostr.Tags{{"relay", "wss://dm.example"}})
	td.store.save(context.Background(), stale)

	// Offline: nothing comes back.
	td.mu.Lock()
	td.offline = true
	td.mu.Unlock()
	td.Get(context.Background(), []string{ev.PubKey, "other"})
	if n := len(td.fetches()); n != 1 {
		t.Fatalf("fetches %d", n)
	}
	// Within the retry hold: not asked again.
	td.Get(context.Background(), []string{ev.PubKey})
	if n := len(td.fetches()); n != 1 {
		t.Fatalf("asked again inside the hold: %d fetches", n)
	}
	// Back online 30 min later: asked again and filed.
	td.mu.Lock()
	td.offline = false
	td.remote[ev.PubKey] = []*nostr.Event{ev}
	td.mu.Unlock()
	td.advance(30 * time.Minute)
	// The stored 10050 is served at once; the fetch runs behind.
	td.Get(context.Background(), []string{ev.PubKey})
	deadline := time.Now().Add(5 * time.Second)
	var got map[string]RelayLists
	for {
		got = td.Known([]string{ev.PubKey})
		if slices.Equal(got[ev.PubKey].Write, []string{"wss://a.example"}) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("list not filed after the network came back: %+v (%d fetches)", got[ev.PubKey], len(td.fetches()))
		}
		time.Sleep(5 * time.Millisecond)
	}
	if n := len(td.fetches()); n != 2 {
		t.Fatalf("fetches %d, want 2", n)
	}
	// The stored 10050 was served all along and the empty answer did not
	// make it fresh: it stays as stored.
	if l := got[ev.PubKey]; !slices.Equal(l.DM, []string{"wss://dm.example"}) {
		t.Fatalf("dm %v", l.DM)
	}
}

// A partial outage: one relay sends a list, none sends EOSE. The pubkeys
// nothing came for are not "no list" (Tron, PR 3512 residual).
func TestRelayDirectoryPartialOutageIsNotNoList(t *testing.T) {
	td := newTestDir(t, nil)
	sk := nostr.GeneratePrivateKey()
	ev := dirSignedList(t, sk, 10002, 100, nostr.Tags{{"r", "wss://a.example"}})
	td.mu.Lock()
	td.remote[ev.PubKey] = []*nostr.Event{ev}
	td.offline = true
	td.mu.Unlock()
	got := td.Get(context.Background(), []string{ev.PubKey, "quiet"})
	if !got[ev.PubKey].HasList() {
		t.Fatal("the list that did come was not filed")
	}
	td.mu.Lock()
	td.offline = false
	td.mu.Unlock()
	td.advance(2 * time.Minute)
	td.Get(context.Background(), []string{ev.PubKey, "quiet"})
	calls := td.fetches()
	if len(calls) != 2 || !slices.Equal(calls[1].authors, []string{"quiet"}) {
		t.Fatalf("calls %+v: the sent list should be fresh, the quiet pubkey asked again", calls)
	}
}
