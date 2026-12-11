package main

import (
	"context"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip11"
)

// A relay's rare and common filters go out together: one REQ per page, not
// one per filter per page as fetchPaged sent them.
func TestPlannedPagedSendsOneREQPerRelayPage(t *testing.T) {
	a, b := newTestKey(t), newTestKey(t)
	now := nostr.Now()
	var held []*nostr.Event
	for _, k := range []testKey{a, b} {
		n := k.sign(t, nostr.Event{Kind: 1, CreatedAt: now - 10})
		r := k.sign(t, nostr.Event{Kind: rareFeedKinds[0], CreatedAt: now - 20, Tags: nostr.Tags{{"d", "x"}}})
		held = append(held, &n, &r)
	}
	fr := &fakeRelays{held: map[string][]*nostr.Event{"wss://x.example": held}}
	withFakePlanner(t, fr)
	since := now - 3600
	asks := map[string][]pagedAsk{"wss://x.example": {
		{Filter: feedRareFilter([]string{a.pk, b.pk}, since)},
		{Filter: feedCommonFilter([]string{a.pk, b.pk}, since)},
	}}
	var got []string
	outs := plannedPaged(context.Background(), asks, importMaxPages, 0, func(ev *nostr.Event) { got = append(got, ev.ID) })
	if len(got) != 4 {
		t.Fatalf("got %d notes, want 4", len(got))
	}
	for i, o := range outs["wss://x.example"] {
		if o.Silent || o.Short || o.Cut {
			t.Fatalf("filter %d: %+v, want a clean read", i, o)
		}
	}
	// Page 1 (the notes), page 2 (from the oldest, inclusive: only seen
	// ones), page 3 (a second earlier: empty). Each page one REQ for both.
	if len(fr.reqs) != 3 {
		t.Fatalf("%d REQs, want 3 (one per page for both filters)", len(fr.reqs))
	}
}

// A relay whose NIP-11 states a cap above the page: a short page is all it
// has, one REQ.
func TestPlannedPagedTrustsAShortPageUnderAStatedCap(t *testing.T) {
	a := newTestKey(t)
	fr := &fakeRelays{held: map[string][]*nostr.Event{"wss://x.example": notesOf(t, a, 3, nostr.Now()-10)}}
	withFakePlanner(t, fr)
	prev := relayInfos
	relayInfos = newNIP11Cache()
	relayInfos.blocked = func(string) error { return nil }
	relayInfos.fetch = func(context.Context, string) (nip11.RelayInformationDocument, error) {
		return nip11.RelayInformationDocument{Limitation: &nip11.RelayLimitationDocument{MaxLimit: 1000}}, nil
	}
	t.Cleanup(func() { relayInfos = prev })
	if _, err := relayInfos.get(context.Background(), "wss://x.example"); err != nil {
		t.Fatal(err)
	}
	since := nostr.Now() - 3600
	plannedPagedOne(context.Background(), []string{"wss://x.example"}, feedCommonFilter([]string{a.pk}, since), importMaxPages, 0, func(*nostr.Event) {})
	if len(fr.reqs) != 1 {
		t.Fatalf("%d REQs, want 1", len(fr.reqs))
	}
}

// A relay that never answers is Silent; one that goes quiet after a page is
// Short.
func TestPlannedPagedSilentAndShort(t *testing.T) {
	a := newTestKey(t)
	withPagingRelays(t, map[string]*pagingRelay{
		"wss://tired.example": {held: notesOf(t, a, 1200, nostr.Now()-10), cap: 300, quiet: 1},
	})
	since := nostr.Timestamp(0)
	res := plannedPagedOne(context.Background(), []string{"wss://dead.example", "wss://tired.example"}, feedCommonFilter([]string{a.pk}, since), importMaxPages, 0, func(*nostr.Event) {})
	if !slices.Equal(res.Silent, []string{"wss://dead.example"}) || !slices.Equal(res.Short, []string{"wss://tired.example"}) {
		t.Fatalf("silent %v short %v", res.Silent, res.Short)
	}
}

// More filters than a relay takes in one REQ go out as several, side by
// side; an ask whose filter rode a REQ that ended with EOSE is answered,
// even when another REQ of the split was refused (Tron, #3522 must-fix 2).
func TestPlannerSplitsALongREQAndKeepsEachAnswer(t *testing.T) {
	p := newRelayPlanner()
	var mu sync.Mutex
	var sizes []int
	p.exec = func(_ context.Context, _ string, fs nostr.Filters) relayAnswer {
		mu.Lock()
		sizes = append(sizes, len(fs))
		mu.Unlock()
		for _, f := range fs {
			if f.Kinds[0] == 1000 { // this REQ is refused
				return relayAnswer{Closed: "error: too many subscriptions"}
			}
		}
		return relayAnswer{EOSE: true}
	}
	n := 2*plannerFiltersPerReq + 4
	asks := make([]planAsk, n)
	for i := range asks {
		asks[i] = planAsk{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1000 + i}}}
	}
	got := p.AskAllNow(context.Background(), asks)
	slices.Sort(sizes)
	if !slices.Equal(sizes, []int{4, plannerFiltersPerReq, plannerFiltersPerReq}) {
		t.Fatalf("REQ sizes %v", sizes)
	}
	for i, ans := range got {
		refused := i < plannerFiltersPerReq // the first REQ carried kind 1000
		if ans.failed() != refused {
			t.Fatalf("ask %d: failed=%v, want %v", i, ans.failed(), refused)
		}
	}
}

// A REQ is closed once every ask in it has stopped waiting (Tron, #3522
// should-fix 4).
func TestPlannerClosesAREQNobodyWaitsFor(t *testing.T) {
	p := newRelayPlanner()
	ended := make(chan error, 1)
	p.exec = func(ctx context.Context, _ string, _ nostr.Filters) relayAnswer {
		<-ctx.Done()
		ended <- ctx.Err()
		return relayAnswer{Err: ctx.Err()}
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		p.AskAllNow(ctx, []planAsk{{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1}}}})
		close(done)
	}()
	time.Sleep(20 * time.Millisecond)
	cancel()
	select {
	case <-ended:
	case <-time.After(2 * time.Second):
		t.Fatal("the REQ stayed open after its only asker gave up")
	}
	<-done
}

// Each relay's rare filter gets its own wait from when its worker starts:
// one shared deadline left the relays queued behind the workers without a
// single rare REQ (Tron, #3522 must-fix 1).
func TestPlannedPagedRareWaitIsPerRelay(t *testing.T) {
	a := newTestKey(t)
	now := nostr.Now()
	held := map[string][]*nostr.Event{}
	relays := []string{"wss://r1.example", "wss://r2.example", "wss://r3.example", "wss://r4.example"}
	for _, r := range relays {
		held[r] = notesOf(t, a, 3, now-10)
	}
	var mu sync.Mutex
	rareREQs := map[string]int{}
	p := newRelayPlanner()
	fr := &fakeRelays{held: held}
	p.exec = func(ctx context.Context, relay string, fs nostr.Filters) relayAnswer {
		time.Sleep(60 * time.Millisecond)
		mu.Lock()
		for _, f := range fs {
			if slices.Contains(f.Kinds, rareFeedKinds[0]) {
				rareREQs[relay]++
			}
		}
		mu.Unlock()
		return fr.exec(ctx, relay, fs)
	}
	prev := relayPlan
	relayPlan = p
	t.Cleanup(func() { relayPlan = prev })
	since := now - 3600
	asks := map[string][]pagedAsk{}
	for _, r := range relays {
		asks[r] = []pagedAsk{
			{Filter: feedRareFilter([]string{a.pk}, since), For: 100 * time.Millisecond},
			{Filter: feedCommonFilter([]string{a.pk}, since)},
		}
	}
	plannedPaged(context.Background(), asks, importMaxPages, 1, func(*nostr.Event) {})
	for _, r := range relays {
		if rareREQs[r] == 0 {
			t.Fatalf("%s: no rare REQ (rare REQs %v)", r, rareREQs)
		}
	}
}

// Catch Up asks each person on their own write relays (the directory's
// lists), not the seed relays only.
func TestCatchUpAsksPeopleOnTheirOwnRelays(t *testing.T) {
	a, b := newTestKey(t), newTestKey(t)
	now := nostr.Now()
	la := a.sign(t, nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: now - 100, Tags: nostr.Tags{{"r", "wss://a-home.example"}}})
	lb := b.sign(t, nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: now - 100, Tags: nostr.Tags{{"r", "wss://b-home.example"}}})
	na := a.sign(t, nostr.Event{Kind: 1, CreatedAt: now - 60, Content: "a"})
	nb := b.sign(t, nostr.Event{Kind: 1, CreatedAt: now - 60, Content: "b"})
	relays := map[string]*pagingRelay{
		"wss://seed.example":   {held: []*nostr.Event{&la, &lb}},
		"wss://a-home.example": {held: []*nostr.Event{&na}},
		"wss://b-home.example": {held: []*nostr.Event{&nb}},
	}
	withPagingRelays(t, relays)
	withTestRelayDir(t, []string{"wss://seed.example"})
	savedCfg, savedPool := config, pool
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(func() { cancel(); config, pool = savedCfg, savedPool })
	config.ImportSeedRelays = []string{"wss://seed.example"}
	pool = nostr.NewSimplePool(ctx)

	since := now - nostr.Timestamp(time.Hour/time.Second)
	got := fetchCatchUpFromNetwork(context.Background(), []string{a.pk, b.pk}, since)
	ids := map[string]bool{}
	for _, ev := range got {
		ids[ev.ID] = true
	}
	if !ids[na.ID] || !ids[nb.ID] || len(got) != 2 {
		t.Fatalf("got %d events (a %v, b %v), want both notes once", len(got), ids[na.ID], ids[nb.ID])
	}
}

// Over a real socket: a relay replaying one genuine note and never sending
// EOSE ends the REQ on the idle wait, with the note once; repeats don't
// restart the wait (Tron, #3522 should-fix 3).
func TestSubscribeOnceEndsOnATrickleOfRepeats(t *testing.T) {
	skipWithoutSockets(t)
	owner := newTestKey(t)
	savedPool, savedIdle := pool, plannerReqTimeout
	t.Cleanup(func() { pool, plannerReqTimeout = savedPool, savedIdle })
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	pool = nostr.NewSimplePool(ctx)
	plannerReqTimeout = 300 * time.Millisecond

	ev := owner.sign(t, nostr.Event{Kind: 1, CreatedAt: nostr.Now() - 3600, Content: "hi"})
	rl := khatru.NewRelay()
	rl.QueryEvents = append(rl.QueryEvents, func(ctx context.Context, _ nostr.Filter) (chan *nostr.Event, error) {
		ch := make(chan *nostr.Event)
		go func() {
			for {
				select {
				case <-ctx.Done():
					return
				case <-time.After(100 * time.Millisecond):
					e := ev
					select {
					case ch <- &e:
					case <-ctx.Done():
						return
					}
				}
			}
		}()
		return ch, nil
	})
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	url := "ws" + strings.TrimPrefix(srv.URL, "http")

	done := make(chan relayAnswer, 1)
	go func() {
		done <- subscribeOnce(ctx, url, nostr.Filters{{Authors: []string{owner.pk}, Kinds: []int{1}, Limit: 10}})
	}()
	select {
	case ans := <-done:
		if len(ans.Events) != 1 || ans.EOSE {
			t.Fatalf("%d events, eose %v: want the one note once, no EOSE", len(ans.Events), ans.EOSE)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("a relay replaying one note held the REQ open past 5 s (idle wait 300 ms)")
	}
}

// A relay over-sending one filter doesn't end the REQ as complete while
// another filter is still coming: the early stop counts per filter (Tron,
// #3522 recheck).
func TestSubscribeOnceCountsEachFiltersLimit(t *testing.T) {
	skipWithoutSockets(t)
	k := newTestKey(t)
	savedPool := pool
	t.Cleanup(func() { pool = savedPool })
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	pool = nostr.NewSimplePool(ctx)

	now := nostr.Now()
	var notes, reacts []*nostr.Event
	for i := range 4 {
		n := k.sign(t, nostr.Event{Kind: 1, CreatedAt: now - nostr.Timestamp(i+1)})
		notes = append(notes, &n)
	}
	r := k.sign(t, nostr.Event{Kind: 7, CreatedAt: now - 1, Content: "+"})
	reacts = append(reacts, &r)
	rl := khatru.NewRelay()
	rl.QueryEvents = append(rl.QueryEvents, func(ctx context.Context, f nostr.Filter) (chan *nostr.Event, error) {
		ch := make(chan *nostr.Event)
		go func() {
			defer close(ch)
			src := notes // ignores the limit: sends all 4
			if slices.Contains(f.Kinds, 7) {
				time.Sleep(200 * time.Millisecond)
				src = reacts
			}
			for _, ev := range src {
				select {
				case ch <- ev:
				case <-ctx.Done():
					return
				}
			}
		}()
		return ch, nil
	})
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	url := "ws" + strings.TrimPrefix(srv.URL, "http")

	ans := subscribeOnce(ctx, url, nostr.Filters{{Kinds: []int{1}, Limit: 2}, {Kinds: []int{7}, Limit: 2}})
	got7 := 0
	for _, ev := range ans.Events {
		if ev.Kind == 7 {
			got7++
		}
	}
	if ans.EOSE && got7 == 0 {
		t.Fatalf("EOSE with no kind 7 (%d events): the over-sent filter ended the REQ", len(ans.Events))
	}
	if got7 != 1 {
		t.Fatalf("kind 7 events %d, want 1", got7)
	}
}
