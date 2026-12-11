package main

import (
	"context"
	"slices"
	"sync"
	"testing"
	"time"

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

// More filters than a relay takes in one REQ go out as several, side by side,
// and the answer is EOSE only when every one ended with it.
func TestPlannerSplitsALongREQ(t *testing.T) {
	p := newRelayPlanner()
	var mu sync.Mutex
	var sizes []int
	p.exec = func(_ context.Context, _ string, fs nostr.Filters) relayAnswer {
		mu.Lock()
		defer mu.Unlock()
		sizes = append(sizes, len(fs))
		return relayAnswer{EOSE: len(fs) != 4}
	}
	fs := make(nostr.Filters, 2*plannerFiltersPerReq+4)
	for i := range fs {
		fs[i] = nostr.Filter{Kinds: []int{i}}
	}
	ans := p.execSplit(context.Background(), "wss://x.example", fs)
	slices.Sort(sizes)
	if !slices.Equal(sizes, []int{4, plannerFiltersPerReq, plannerFiltersPerReq}) {
		t.Fatalf("REQ sizes %v", sizes)
	}
	if ans.EOSE {
		t.Fatal("one REQ without EOSE: the joined answer must not be EOSE")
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
