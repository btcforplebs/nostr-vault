package main

import (
	"context"
	"fmt"
	"os"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// LoadOlder("following", now) against fake relays, some of them slow: the
// call the apps wait 8 s on (Tao #3521 measured 15.4 s). The same file runs
// on master and the branch. Skipped unless NV_RELAYLOAD_BENCH=1.
//
// 1,000 follows, 60 write relays, each follow on 3 (one in ten also on an
// owner relay), 3 notes on each. 5 relays never answer, 5 send their page
// and then never send EOSE; both wait out the REQ (its deadline, or the
// 10 s idle wait). A page from any other relay costs 20 ms. Relay lists are
// held before the clock starts.
func TestLoadOlderSlowRelaysBench(t *testing.T) {
	if os.Getenv("NV_RELAYLOAD_BENCH") == "" {
		t.Skip("set NV_RELAYLOAD_BENCH=1")
	}
	withTestFeedDB(t)
	const nFollows, nRelays = 1000, 60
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
		for j := range 3 {
			n := k.sign(t, nostr.Event{Kind: nostr.KindTextNote, CreatedAt: now - nostr.Timestamp(60*(j+1)), Content: fmt.Sprint("n", j)})
			for _, r := range where {
				held[r] = append(held[r], &n)
			}
		}
	}
	owner := newTestKey(t)
	withOwnerFollowing(t, owner, follows...)
	config.FeedSyncRelays = owners
	config.ImportSeedRelays = owners

	fr := &fakeRelays{held: held}
	hang, quiet := map[string]bool{}, map[string]bool{}
	for i := range 5 {
		hang[relayName(i)] = true
		quiet[relayName(5+i)] = true
	}
	var reqs atomic.Int64
	prevPage := importPage
	importPage = func(_ context.Context, url string, f nostr.Filter) ([]*nostr.Event, bool) {
		var hits []*nostr.Event
		for _, ev := range held[url] {
			if f.Matches(ev) {
				hits = append(hits, ev)
			}
		}
		return hits, true
	}
	t.Cleanup(func() { importPage = prevPage })
	prevExec := relayPlan.exec
	relayPlan.exec = func(ctx context.Context, relay string, fs nostr.Filters) relayAnswer {
		reqs.Add(1)
		wait := func() {
			select {
			case <-ctx.Done():
			case <-time.After(plannerReqTimeout):
			}
		}
		switch {
		case hang[relay]:
			wait()
			return relayAnswer{Err: context.DeadlineExceeded}
		case quiet[relay]:
			ans := fr.exec(ctx, relay, fs)
			wait()
			ans.EOSE, ans.Err = false, context.DeadlineExceeded
			return ans
		}
		time.Sleep(20 * time.Millisecond)
		return fr.exec(ctx, relay, fs)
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
	d.Get(context.Background(), follows) // lists held before the clock starts

	reqs.Store(0)
	start := time.Now()
	res := loadOlder(context.Background(), "following", now+1)
	t.Logf("LoadOlder following: %s, %d REQs, %d stored, %d relays, %d unreached, done=%v",
		time.Since(start).Round(time.Millisecond), reqs.Load(), res.Stored, res.Relays, len(res.Unreached), res.Done)
}
