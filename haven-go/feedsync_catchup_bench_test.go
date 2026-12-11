package main

import (
	"context"
	"fmt"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// One feed catch-up round (feedCatchupPulls: the owner's relays, then the
// follows' own relays) against fake relays, counting wire REQs and wall
// time. The same file runs on master and on the branch. Skipped unless
// NV_RELAYLOAD_BENCH=1.
//
// A REQ is one importPage call outside the Planner, or one Planner REQ (the
// Planner's exec, here passed on to the fake relays one filter at a time and
// not counted again). 1,000 follows, 60 write relays, each follow on 3 of
// them (one in ten also on an owner relay), 3 notes and 1 rare-kind event
// on each relay they list. NV_BENCH_DOWN relays never answer (default 5). A
// page costs 20 ms; a relay that never answers costs 200 ms.
func TestFeedCatchupRoundBench(t *testing.T) {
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
	now := nostr.Timestamp(time.Now().Unix())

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
		for _, r := range append(append([]string{}, owners...), "wss://purplepag.es") {
			held[r] = append(held[r], &list)
		}
		evs := []nostr.Event{k.sign(t, nostr.Event{Kind: rareFeedKinds[0], CreatedAt: now - 30, Tags: nostr.Tags{{"d", "x"}}})}
		for j := range 3 {
			evs = append(evs, k.sign(t, nostr.Event{Kind: nostr.KindTextNote, CreatedAt: now - nostr.Timestamp(60*(j+1)), Content: fmt.Sprint("n", j)}))
		}
		for j := range evs {
			for _, r := range where {
				held[r] = append(held[r], &evs[j])
			}
		}
	}
	down := map[string]bool{}
	for i := range nDown {
		down[relayName(i)] = true
	}

	var reqs atomic.Int64
	type viaPlanner struct{}
	prevPage := importPage
	importPage = func(ctx context.Context, url string, f nostr.Filter) ([]*nostr.Event, bool) {
		if ctx.Value(viaPlanner{}) == nil {
			reqs.Add(1)
		}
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
	prevExec := relayPlan.exec
	relayPlan.exec = func(ctx context.Context, relay string, fs nostr.Filters) relayAnswer {
		reqs.Add(1)
		var (
			mu  sync.Mutex
			wg  sync.WaitGroup
			out = relayAnswer{EOSE: true}
		)
		for _, f := range fs {
			wg.Add(1)
			go func(f nostr.Filter) {
				defer wg.Done()
				evs, eose := importPage(context.WithValue(ctx, viaPlanner{}, true), relay, f)
				mu.Lock()
				defer mu.Unlock()
				out.Events = append(out.Events, evs...)
				out.EOSE = out.EOSE && eose
			}(f)
		}
		wg.Wait()
		return out
	}
	t.Cleanup(func() { relayPlan.exec = prevExec })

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
	// Lists first (same on both), so the round itself is what's measured.
	lists := followWriteRelays(ctx, follows, owners)
	listReqs := reqs.Load()
	plan := feedOutboxPlan(follows, lists, owners, feedOutboxCoverage, feedOutboxMaxExtra)

	since := now - 3600
	common := nostr.Filter{Authors: follows, Kinds: feedPullKinds(), Since: &since}
	got := map[string]bool{}
	var gmu sync.Mutex
	start := time.Now()
	complete := feedCatchupPulls(ctx, owners, common, func() map[string][]string { return plan }, nil, since, func(ev *nostr.Event) {
		gmu.Lock()
		got[ev.PubKey] = true
		gmu.Unlock()
	}, newFeedRoundStreaks())
	if os.Getenv("NV_BENCH_CATCHUP_DVM") != "" {
		// Catch Up (local DVM) for the same follows with nothing local:
		// every one is asked of the network.
		savedCfg, savedPool := config, pool
		pctx, cancel := context.WithCancel(ctx)
		config.ImportSeedRelays = owners
		pool = nostr.NewSimplePool(pctx)
		before := reqs.Load()
		cstart := time.Now()
		notes, _ := computeCatchUpNotes(ctx, follows)
		t.Logf("Catch Up: %d REQs, %s, %d of %d people found", reqs.Load()-before, time.Since(cstart).Round(time.Millisecond), len(notes), nFollows)
		cancel()
		config, pool = savedCfg, savedPool
		return
	}
	t.Logf("feed catch-up round: %d REQs, %s, %d of %d follows reached, %d extra relays, complete=%v (lists: %d REQs before)",
		reqs.Load()-listReqs, time.Since(start).Round(time.Millisecond), len(got), nFollows, len(plan), complete, listReqs)
}
