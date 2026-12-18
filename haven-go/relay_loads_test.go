package main

import (
	"context"
	"slices"
	"sort"
	"sync"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// fakeRelays answers planner REQs from what each relay holds: newest first,
// each filter up to its limit, like a relay with no cap of its own. A relay
// in down answers nothing and no EOSE.
type fakeRelays struct {
	mu   sync.Mutex
	held map[string][]*nostr.Event
	down map[string]bool
	reqs []string // relay per REQ
}

func (f *fakeRelays) exec(_ context.Context, relay string, fs nostr.Filters) relayAnswer {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.reqs = append(f.reqs, relay)
	if f.down[relay] {
		return relayAnswer{}
	}
	var out []*nostr.Event
	for _, flt := range fs {
		var hits []*nostr.Event
		for _, ev := range f.held[relay] {
			if flt.Matches(ev) {
				hits = append(hits, ev)
			}
		}
		sort.Slice(hits, func(i, j int) bool { return hits[i].CreatedAt > hits[j].CreatedAt })
		if flt.Limit > 0 && len(hits) > flt.Limit {
			hits = hits[:flt.Limit]
		}
		out = append(out, hits...)
	}
	return relayAnswer{Events: out, EOSE: true}
}

func withFakePlanner(t *testing.T, f *fakeRelays) {
	t.Helper()
	prev := relayPlan
	p := newRelayPlanner()
	p.exec = f.exec
	p.after = func(_ time.Duration, fn func()) { time.AfterFunc(5*time.Millisecond, fn) }
	relayPlan = p
	t.Cleanup(func() { relayPlan = prev })
}

func withTestFeedDB(t *testing.T) {
	t.Helper()
	prev := feedDB
	db := fallbackBackend(t.TempDir() + "/feed")
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	feedDB = db
	t.Cleanup(func() { db.Close(); feedDB = prev })
}

func TestLoadPostsPagesEachRelayFromItsOwnCursor(t *testing.T) {
	withTestFeedDB(t)
	a, b := newTestKey(t), newTestKey(t)
	aNotes := notesOf(t, a, 150, 100_000) // on x: two pages
	bNotes := notesOf(t, b, 20, 100_000)  // on own: one short page
	fr := &fakeRelays{held: map[string][]*nostr.Event{
		"wss://x.example":   aNotes,
		"wss://own.example": bNotes,
	}}
	withFakePlanner(t, fr)
	env := routeEnv{
		OwnRead: []string{"wss://own.example"},
		Lists: map[string]RelayLists{
			a.pk: {Pubkey: a.pk, Write: []string{"wss://x.example"}},
			b.pk: {Pubkey: b.pk, Write: []string{"wss://own.example"}},
		},
	}
	book := newCursorBook()
	keep := func(*nostr.Event) bool { return true }
	ctx := context.Background()

	r1 := loadPosts(ctx, time.Now(), env, []string{a.pk, b.pk}, 200_000, book, true, keep)
	if r1.Stored != 120 || r1.Done || r1.Relays != 2 {
		t.Fatalf("first page %+v, want 100 of a + 20 of b stored, not done, 2 relays", r1)
	}
	r2 := loadPosts(ctx, time.Now(), env, []string{a.pk, b.pk}, 200_000, book, true, keep)
	// x's cursor moved to its page's oldest (inclusive): the boundary note
	// comes again and is not stored twice. own is done and not asked again.
	if r2.Stored != 50 || !r2.Done {
		t.Fatalf("second page %+v, want the 50 older notes of a and done", r2)
	}
	if n := slices.Index(fr.reqs[2:], "wss://own.example"); n >= 0 {
		t.Fatalf("a done relay was asked again: %v", fr.reqs)
	}
}

func TestLoadPostsReplansAFailedRelay(t *testing.T) {
	withTestFeedDB(t)
	a, b := newTestKey(t), newTestKey(t)
	fr := &fakeRelays{
		held: map[string][]*nostr.Event{"wss://z.example": notesOf(t, a, 5, 100_000)},
		down: map[string]bool{"wss://y.example": true},
	}
	withFakePlanner(t, fr)
	env := routeEnv{Lists: map[string]RelayLists{
		a.pk: {Pubkey: a.pk, Write: []string{"wss://y.example", "wss://z.example"}},
		b.pk: {Pubkey: b.pk, Write: []string{"wss://y.example"}},
	}}
	// Coverage 2 asks a on y and z, b on y. y is down: the re-plan finds no
	// relay for b, and a is already on z.
	res := loadPosts(context.Background(), time.Now(), env, []string{a.pk, b.pk}, 200_000, newCursorBook(), true, func(*nostr.Event) bool { return true })
	if res.Stored != 5 {
		t.Fatalf("stored %d, want a's 5 from z", res.Stored)
	}
	if !slices.Equal(res.Unreached, []string{b.pk}) {
		t.Fatalf("unreached %v, want [b]", res.Unreached)
	}
	if res.Done {
		t.Fatal("a load with a failed relay reported done")
	}
}

func TestLoadPostsRefusesForgedIDs(t *testing.T) {
	withTestFeedDB(t)
	a := newTestKey(t)
	notes := notesOf(t, a, 3, 100_000)
	forged := *notes[0]
	forged.Content = "not what was signed" // id no longer the hash
	fr := &fakeRelays{held: map[string][]*nostr.Event{"wss://own.example": {&forged, notes[1], notes[2]}}}
	withFakePlanner(t, fr)
	env := routeEnv{OwnRead: []string{"wss://own.example"}, Lists: map[string]RelayLists{}}
	res := loadPosts(context.Background(), time.Now(), env, []string{a.pk}, 200_000, newCursorBook(), true, func(*nostr.Event) bool { return true })
	if res.Stored != 2 {
		t.Fatalf("stored %d, want the 2 genuine notes", res.Stored)
	}
}

func TestLoadThreadFindsTheNoteTierByTier(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	author, replier := newTestKey(t), newTestKey(t)
	root := author.sign(t, nostr.Event{Kind: 1, CreatedAt: 1000, Content: "root"})
	reply := replier.sign(t, nostr.Event{Kind: 1, CreatedAt: 1001, Content: "reply", Tags: nostr.Tags{{"e", root.ID}}})
	fr := &fakeRelays{held: map[string][]*nostr.Event{
		// Only the hint holds the note itself; nobody's read relays do.
		"wss://hint.example": {&root, &reply},
	}}
	withFakePlanner(t, fr)
	res := loadThread(context.Background(), root.ID, author.pk, "wss://hint.example")
	ids := map[string]bool{}
	for _, ev := range res.Events {
		ids[ev.ID] = true
	}
	if !ids[root.ID] || !ids[reply.ID] {
		t.Fatalf("events %v: want the note and its reply", ids)
	}
	if res.Stored != 0 {
		t.Fatalf("stored %d, want 0: neither is the owner or a follow", res.Stored)
	}
}

func TestBookResetsBackAtTheTop(t *testing.T) {
	name := "test-feed-" + time.Now().String()
	b1 := bookFor(name, 1000)
	b1.set("k", nil)
	if b2 := bookFor(name, 900); b2 != b1 {
		t.Fatal("an older until started a new book")
	}
	if b3 := bookFor(name, 2000); b3 == b1 {
		t.Fatal("a newer until (back at the top) kept the old cursors")
	}
}

// Every filter loadThread sends has a limit, so the REQ the note's own
// filter joins ends as soon as each filter is full instead of waiting out
// EOSE or the idle timeout.
func TestLoadThreadFiltersAllCapped(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	author := newTestKey(t)
	root := author.sign(t, nostr.Event{Kind: 1, CreatedAt: 1000, Content: "root"})
	fr := &fakeRelays{held: map[string][]*nostr.Event{"wss://hint.example": {&root}}}
	withFakePlanner(t, fr)
	var mu sync.Mutex
	var sent nostr.Filters
	exec := relayPlan.exec
	relayPlan.exec = func(ctx context.Context, relay string, fs nostr.Filters) relayAnswer {
		mu.Lock()
		sent = append(sent, fs...)
		mu.Unlock()
		return exec(ctx, relay, fs)
	}
	loadThread(context.Background(), root.ID, author.pk, "wss://hint.example")
	mu.Lock()
	defer mu.Unlock()
	var sawSelf bool
	for _, f := range sent {
		if f.Limit <= 0 {
			t.Errorf("filter %v has no limit", f)
		}
		if slices.Contains(f.IDs, root.ID) {
			sawSelf = true
			if f.Limit != 1 {
				t.Errorf("self filter limit %d, want 1", f.Limit)
			}
		}
	}
	if !sawSelf {
		t.Fatal("note's own filter never sent")
	}
}
