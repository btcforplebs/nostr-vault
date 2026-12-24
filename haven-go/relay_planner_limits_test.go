package main

import (
	"context"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// relaySending is a relay that answers any REQ with evs, whatever the limits
// say, and then either ends (EOSE) or stays open.
func relaySending(t *testing.T, evs []*nostr.Event, end bool) string {
	t.Helper()
	skipWithoutSockets(t)
	savedPool := pool
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(func() { cancel(); pool = savedPool })
	pool = nostr.NewSimplePool(ctx)
	rl := khatru.NewRelay()
	rl.QueryEvents = append(rl.QueryEvents, func(ctx context.Context, f nostr.Filter) (chan *nostr.Event, error) {
		ch := make(chan *nostr.Event)
		go func() {
			defer close(ch)
			for _, ev := range evs {
				if !f.Matches(ev) {
					continue
				}
				select {
				case ch <- ev:
				case <-ctx.Done():
					return
				}
			}
			if !end {
				<-ctx.Done()
			}
		}()
		return ch, nil
	})
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	return "ws" + strings.TrimPrefix(srv.URL, "http")
}

// A thread's REQ asks for up to 500 replies and the note itself. Each filter's
// limit holds on its own, whether the relay ends the REQ or leaves it open.
func TestSubscribeOnceKeepsEachFiltersLimit(t *testing.T) {
	k := newTestKey(t)
	root := strings.Repeat("a", 64)
	now := nostr.Now()
	var replies []*nostr.Event
	for i := range 650 {
		ev := k.sign(t, nostr.Event{Kind: 1, CreatedAt: now - nostr.Timestamp(i), Tags: nostr.Tags{{"e", root}}})
		replies = append(replies, &ev)
	}
	about := nostr.Filter{Tags: nostr.TagMap{"e": []string{root}}, Kinds: []int{1}, Limit: 500}
	self := nostr.Filter{IDs: []string{root}, Limit: 1}
	for name, end := range map[string]bool{"ends": true, "stays open": false} {
		t.Run(name, func(t *testing.T) {
			url := relaySending(t, replies, end)
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			ans := subscribeOnce(ctx, url, nostr.Filters{about, self})
			if len(ans.Events) != 500 {
				t.Fatalf("%d events, want 500", len(ans.Events))
			}
			if !end && ans.EOSE {
				t.Fatal("EOSE although the note never came")
			}
		})
	}
}

// Two filters that share events: everything a relay may send within both
// limits is kept, in whatever order it comes.
func TestFilterRoomSharedEvents(t *testing.T) {
	a, b, both := []int{0}, []int{1}, []int{0, 1}
	limits := nostr.Filters{{Limit: 2}, {Limit: 2}}
	for name, tc := range map[string]struct {
		filters nostr.Filters
		sent    [][]int
		kept    int
	}{
		"shared first, then one filter's own": {limits, [][]int{both, both, a, a}, 4},
		"shared first, then the other's own":  {limits, [][]int{both, both, b, b}, 4},
		"past both limits":                    {limits, [][]int{both, both, a, a, b, both}, 4},
		"one filter past its own limit":       {limits, [][]int{a, a, a, a, b}, 3},
		"a filter without a limit":            {nostr.Filters{{Limit: 1}, {}}, [][]int{a, a, b, b, both}, 4},
		"matches nothing":                     {limits, [][]int{nil, a}, 1},
	} {
		room := newFilterRoom(tc.filters)
		kept := 0
		for _, m := range tc.sent {
			if room.take(m) {
				kept++
			}
		}
		if kept != tc.kept {
			t.Errorf("%s: kept %d, want %d", name, kept, tc.kept)
		}
	}
}
