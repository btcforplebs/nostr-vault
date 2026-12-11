package main

import (
	"context"
	"sync"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// withLoadBudget shrinks loadPosts' time budget for a test.
func withLoadBudget(t *testing.T, first, total time.Duration) {
	t.Helper()
	pf, pt, pm := loadFirstPassBy, loadPageBudget, loadReplanMin
	loadFirstPassBy, loadPageBudget, loadReplanMin = first, total, total/10
	t.Cleanup(func() { loadFirstPassBy, loadPageBudget, loadReplanMin = pf, pt, pm })
}

// slowRelays wraps fakeRelays: a relay in slow sends what it holds only
// after its REQ's deadline; one in hang never answers (until the REQ ends,
// or 10 s, the idle wait).
type slowRelays struct {
	*fakeRelays
	slow, hang map[string]bool
}

func (s *slowRelays) exec(ctx context.Context, relay string, fs nostr.Filters) relayAnswer {
	switch {
	case s.hang[relay]:
		select {
		case <-ctx.Done():
		case <-time.After(plannerReqTimeout):
		}
		return relayAnswer{Err: context.DeadlineExceeded}
	case s.slow[relay]:
		// Sends its page, then stays quiet without EOSE until the REQ ends.
		ans := s.fakeRelays.exec(ctx, relay, fs)
		select {
		case <-ctx.Done():
		case <-time.After(plannerReqTimeout):
		}
		ans.EOSE = false
		ans.Err = context.DeadlineExceeded
		return ans
	}
	return s.fakeRelays.exec(ctx, relay, fs)
}

// A relay that never answers and one that never ends its answer don't hold
// the page past its budget (Tao #3521: 15.4 s). The quiet one's notes are
// kept and its cursor stays; the dead one's authors are re-planned or
// reported unreached.
func TestLoadPostsKeepsItsTimeBudget(t *testing.T) {
	withTestFeedDB(t)
	withLoadBudget(t, 150*time.Millisecond, 300*time.Millisecond)
	a, b := newTestKey(t), newTestKey(t)
	sr := &slowRelays{
		fakeRelays: &fakeRelays{held: map[string][]*nostr.Event{
			"wss://own.example":   notesOf(t, a, 3, 100_000),
			"wss://quiet.example": notesOf(t, b, 3, 100_000),
		}},
		slow: map[string]bool{"wss://quiet.example": true},
		hang: map[string]bool{"wss://dead.example": true},
	}
	prev := relayPlan
	p := newRelayPlanner()
	p.exec = sr.exec
	p.after = func(_ time.Duration, fn func()) { time.AfterFunc(5*time.Millisecond, fn) }
	relayPlan = p
	t.Cleanup(func() { relayPlan = prev })

	c := newTestKey(t)
	env := routeEnv{OwnRead: []string{"wss://own.example"}, Lists: map[string]RelayLists{
		b.pk: {Pubkey: b.pk, Write: []string{"wss://quiet.example"}},
		c.pk: {Pubkey: c.pk, Write: []string{"wss://dead.example"}},
	}}
	book := newCursorBook()
	start := time.Now()
	res := loadPosts(context.Background(), start, env, []string{a.pk, b.pk, c.pk}, 200_000, book, true, func(*nostr.Event) bool { return true })
	if took := time.Since(start); took > time.Second {
		t.Fatalf("took %s, budget 300 ms", took)
	}
	if res.Stored != 6 {
		t.Fatalf("stored %d, want a's 3 and the quiet relay's 3", res.Stored)
	}
	if res.Done {
		t.Fatal("done with a relay that ended Short")
	}
	key := cursorKey("wss://quiet.example", filterChunkID(nostr.Filter{Kinds: feedKinds, Authors: []string{b.pk}, Limit: loadPageLimit}))
	if u, done := book.get(key); done || u == nil || *u != 200_000 {
		t.Fatalf("quiet relay's cursor moved: until %v done %v", u, done)
	}
	if len(res.Unreached) != 1 || res.Unreached[0] != c.pk {
		t.Fatalf("unreached %v, want [c]", res.Unreached)
	}
}

// A REQ ends at its asks' By with what came so far.
func TestPlannerEndsAREQAtItsBy(t *testing.T) {
	p := newRelayPlanner()
	p.exec = func(ctx context.Context, _ string, _ nostr.Filters) relayAnswer {
		<-ctx.Done()
		return relayAnswer{Err: ctx.Err()}
	}
	start := time.Now()
	got := p.AskAllNow(context.Background(), []planAsk{{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1}}, By: start.Add(100 * time.Millisecond)}})
	if took := time.Since(start); took > time.Second || !got[0].failed() {
		t.Fatalf("took %s, failed %v: want ended at By", took, got[0].failed())
	}
	// A merged REQ waits for its latest By; one ask with no By keeps it open.
	by1, by2 := start.Add(time.Second), start.Add(2*time.Second)
	if got := reqBy([]*pendingAsk{{ask: planAsk{By: by1}}, {ask: planAsk{By: by2}}}); !got.Equal(by2) {
		t.Fatalf("reqBy %v, want the latest", got)
	}
	if got := reqBy([]*pendingAsk{{ask: planAsk{By: by1}}, {ask: planAsk{}}}); !got.IsZero() {
		t.Fatalf("reqBy %v, want none", got)
	}
}

// A stranger's profile notes come back in Events and stay out of /feed;
// a follow's go to /feed (Tron #8 on #3521).
func TestLoadProfileKeepsStrangersOutOfFeed(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	owner, friend, stranger := newTestKey(t), newTestKey(t), newTestKey(t)
	withOwnerFollowing(t, owner, friend.pk)
	config.ImportSeedRelays = []string{"wss://seed.example"}
	fr := &fakeRelays{held: map[string][]*nostr.Event{
		"wss://seed.example": append(notesOf(t, friend, 2, 100_000), notesOf(t, stranger, 3, 100_000)...),
	}}
	withFakePlanner(t, fr)

	res := loadProfile(context.Background(), stranger.pk, 200_000)
	if res.Stored != 0 || len(res.Events) != 3 {
		t.Fatalf("stranger: stored %d, events %d; want 0 and 3", res.Stored, len(res.Events))
	}
	res = loadProfile(context.Background(), friend.pk, 200_000)
	if res.Stored != 2 || len(res.Events) != 0 {
		t.Fatalf("follow: stored %d, events %d; want 2 and 0", res.Stored, len(res.Events))
	}
}

// A By ask and a no-By ask in the same window go out as separate REQs, so
// the no-By one (a loadThread ask) can't hold the page past its By (Tron,
// #3525 should-fix 1).
func TestPlannerKeepsByAndNoByApart(t *testing.T) {
	p := newRelayPlanner()
	p.after = func(_ time.Duration, fn func()) { time.AfterFunc(20*time.Millisecond, fn) }
	var mu sync.Mutex
	reqs := 0
	p.exec = func(ctx context.Context, _ string, _ nostr.Filters) relayAnswer {
		mu.Lock()
		reqs++
		mu.Unlock()
		select { // hangs until its REQ ends
		case <-ctx.Done():
		case <-time.After(3 * time.Second):
		}
		return relayAnswer{Err: context.DeadlineExceeded}
	}
	plain := p.Ask("wss://x.example", nostr.Filter{Kinds: []int{1}})
	start := time.Now()
	p.AskAll(context.Background(), []planAsk{{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1}}, By: start.Add(150 * time.Millisecond)}})
	if took := time.Since(start); took > time.Second {
		t.Fatalf("the By ask took %s: a no-By ask in its REQ held it", took)
	}
	<-plain
	if reqs != 2 {
		t.Fatalf("%d REQs, want 2 (By and no-By apart)", reqs)
	}
}

// A key that isn't done goes on from its own cursor even when the caller's
// until is older (Tron, #3525 should-fix 2): the span between is asked.
func TestLoadPostsAsksFromTheCursorNotPastIt(t *testing.T) {
	withTestFeedDB(t)
	a := newTestKey(t)
	var mu sync.Mutex
	var untils []nostr.Timestamp
	prev := relayPlan
	p := newRelayPlanner()
	p.after = func(_ time.Duration, fn func()) { time.AfterFunc(5*time.Millisecond, fn) }
	p.exec = func(_ context.Context, _ string, fs nostr.Filters) relayAnswer {
		mu.Lock()
		defer mu.Unlock()
		for _, f := range fs {
			untils = append(untils, *f.Until)
		}
		return relayAnswer{EOSE: true}
	}
	relayPlan = p
	t.Cleanup(func() { relayPlan = prev })
	env := routeEnv{OwnRead: []string{"wss://own.example"}, Lists: map[string]RelayLists{}}
	book := newCursorBook()
	f := nostr.Filter{Kinds: feedKinds, Authors: []string{a.pk}, Limit: loadPageLimit}
	cur := nostr.Timestamp(150_000)
	book.set(cursorKey("wss://own.example", filterChunkID(f)), &cur)
	loadPosts(context.Background(), time.Now(), env, []string{a.pk}, 100_000, book, true, func(*nostr.Event) bool { return true })
	if len(untils) != 1 || untils[0] != 150_000 {
		t.Fatalf("asked until %v, want [150000] (the cursor)", untils)
	}
}

// Only the authors a Short relay sent notes for are kept out of Unreached
// (Tron, #3525 low).
func TestLoadPostsPartlyMeansSentNotes(t *testing.T) {
	withTestFeedDB(t)
	withLoadBudget(t, 150*time.Millisecond, 300*time.Millisecond)
	a, b := newTestKey(t), newTestKey(t)
	sr := &slowRelays{
		fakeRelays: &fakeRelays{held: map[string][]*nostr.Event{"wss://quiet.example": notesOf(t, a, 2, 100_000)}},
		slow:       map[string]bool{"wss://quiet.example": true},
	}
	prev := relayPlan
	p := newRelayPlanner()
	p.exec = sr.exec
	p.after = func(_ time.Duration, fn func()) { time.AfterFunc(5*time.Millisecond, fn) }
	relayPlan = p
	t.Cleanup(func() { relayPlan = prev })
	env := routeEnv{Lists: map[string]RelayLists{
		a.pk: {Pubkey: a.pk, Write: []string{"wss://quiet.example"}},
		b.pk: {Pubkey: b.pk, Write: []string{"wss://quiet.example"}},
	}}
	res := loadPosts(context.Background(), time.Now(), env, []string{a.pk, b.pk}, 200_000, newCursorBook(), true, func(*nostr.Event) bool { return true })
	if len(res.Unreached) != 1 || res.Unreached[0] != b.pk {
		t.Fatalf("unreached %v, want [b]: a's notes came, b's didn't", res.Unreached)
	}
}
