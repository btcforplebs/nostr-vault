package main

import (
	"context"
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// A cold Following sync (no relay lists held, empty feed) against fake
// relays, counting REQs (importPage calls, one per page) and wall time. The
// same file runs on master and on this branch for the before/after numbers
// (lane E3). Skipped unless NV_RELAYLOAD_BENCH=1.
//
// 1,000 follows, 60 write relays, each follow listing 3 of them (one in ten
// also an owner relay), 3 notes on each relay they list. 5 of the 60 never
// answer. Lists sit on the owner's two relays and on purplepag.es. A page
// costs 20 ms; a relay that never answers costs 200 ms.
func TestColdFollowingSyncBench(t *testing.T) {
	if os.Getenv("NV_RELAYLOAD_BENCH") == "" {
		t.Skip("set NV_RELAYLOAD_BENCH=1")
	}
	const nFollows, nRelays = 1000, 60
	nDown := 5
	if os.Getenv("NV_BENCH_DOWN") == "0" {
		nDown = 0
	}
	owners := []string{"wss://own1.example", "wss://own2.example"}
	relayName := func(i int) string { return fmt.Sprintf("wss://r%02d.example", i) }

	held := map[string][]*nostr.Event{}
	var follows []string
	for i := range nFollows {
		k := newTestKey(t)
		follows = append(follows, k.pk)
		picks := []int{i % nRelays, (i*7 + 3) % nRelays, (i*13 + 5) % nRelays}
		tags := nostr.Tags{}
		var where []string
		for _, p := range picks {
			tags = append(tags, nostr.Tag{"r", relayName(p)})
			where = append(where, relayName(p))
		}
		if i%10 == 0 {
			tags = append(tags, nostr.Tag{"r", owners[0]})
			where = append(where, owners[0])
		}
		list := k.sign(t, nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: 50_000, Tags: tags})
		for _, r := range append(slices2(owners), "wss://purplepag.es") {
			held[r] = append(held[r], &list)
		}
		for j := range 3 {
			n := k.sign(t, nostr.Event{Kind: nostr.KindTextNote, CreatedAt: nostr.Timestamp(time.Now().Unix()) - nostr.Timestamp(60*(j+1)), Content: fmt.Sprint("n", j)})
			for _, r := range where {
				held[r] = append(held[r], &n)
			}
		}
	}
	down := map[string]bool{}
	for i := range nDown {
		down[relayName(i)] = true
	}

	var mu sync.Mutex
	reqs := 0
	prevPage := importPage
	importPage = func(ctx context.Context, url string, f nostr.Filter) ([]*nostr.Event, bool) {
		mu.Lock()
		reqs++
		mu.Unlock()
		if down[url] {
			time.Sleep(200 * time.Millisecond)
			return nil, false
		}
		time.Sleep(20 * time.Millisecond)
		var hits []*nostr.Event
		for _, ev := range held[url] {
			if f.Matches(ev) {
				hits = append(hits, ev)
				if f.Limit > 0 && len(hits) >= f.Limit {
					break
				}
			}
		}
		return hits, true
	}
	t.Cleanup(func() { importPage = prevPage })

	// A fresh directory that reads lists from the owner's relays (master
	// doesn't use it; this branch does).
	prevDir := relayDir
	d := newRelayDirectory()
	d.readFrom = func() []string { return owners }
	mem := newMemDirStore()
	d.store = func() dirStore { return mem }
	d.statePath = func() string { return "/bench/relay_directory.json" }
	d.stateFs = func() afero.Fs { return nil }
	d.canFetch = func() bool { return true }
	d.isOwner = func(string) bool { return false }
	d.broadcast = nil
	relayDir = d
	t.Cleanup(func() { relayDir = prevDir })

	ctx := context.Background()
	start := time.Now()
	lists := followWriteRelays(ctx, follows, owners)
	listReqs := reqs
	plan := feedOutboxPlan(follows, lists, owners, feedOutboxCoverage, feedOutboxMaxExtra)
	got := map[string]bool{}
	var gmu sync.Mutex
	since := nostr.Timestamp(time.Now().Add(-time.Hour).Unix())
	pullFeedOutbox(ctx, plan, nil, since, func(ev *nostr.Event) {
		gmu.Lock()
		got[ev.PubKey] = true
		gmu.Unlock()
	}, map[string]int{})
	// The owner's relays reach the follows that list them.
	for _, r := range owners {
		evs, _ := importPage(ctx, r, nostr.Filter{Kinds: []int{1}, Authors: follows, Since: &since, Limit: 5000})
		for _, ev := range evs {
			got[ev.PubKey] = true
		}
	}
	t.Logf("cold Following sync: %d REQs (%d for relay lists), %d extra relays planned, %s, %d of %d follows reached",
		reqs, listReqs, len(plan), time.Since(start).Round(time.Millisecond), len(got), nFollows)
}

func slices2(xs []string) []string { return append([]string{}, xs...) }
