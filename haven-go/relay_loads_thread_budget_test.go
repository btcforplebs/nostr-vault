package main

import (
	"context"
	"os"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// threadBenchRelays: the owner's read relays and the author's relays for a
// thread, some dead (never answer), some quiet (send, then never EOSE), the
// rest 20 ms a page. Only the hint and one quiet relay hold the note.
func threadBenchSetup(t *testing.T) (root nostr.Event, author testKey, exec func(context.Context, string, nostr.Filters) relayAnswer, reqs *atomic.Int64) {
	t.Helper()
	author, replier := newTestKey(t), newTestKey(t)
	root = author.sign(t, nostr.Event{Kind: 1, CreatedAt: 1000, Content: "root"})
	reply := replier.sign(t, nostr.Event{Kind: 1, CreatedAt: 1001, Content: "reply", Tags: nostr.Tags{{"e", root.ID}}})
	react := replier.sign(t, nostr.Event{Kind: 7, CreatedAt: 1002, Content: "+", Tags: nostr.Tags{{"e", root.ID}}})
	fr := &fakeRelays{held: map[string][]*nostr.Event{
		"wss://own-ok.example":    {&reply},
		"wss://own-quiet.example": {&react, &root},
		"wss://hint.example":      {&root, &reply, &react},
		"wss://a-ok.example":      {&reply},
	}}
	dead := map[string]bool{"wss://own-dead1.example": true, "wss://own-dead2.example": true, "wss://a-dead.example": true}
	quiet := map[string]bool{"wss://own-quiet.example": true, "wss://a-quiet.example": true}
	reqs = &atomic.Int64{}
	exec = func(ctx context.Context, relay string, fs nostr.Filters) relayAnswer {
		reqs.Add(1)
		wait := func() {
			select {
			case <-ctx.Done():
			case <-time.After(plannerReqTimeout):
			}
		}
		switch {
		case dead[relay]:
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
	return root, author, exec, reqs
}

func withThreadBench(t *testing.T, author testKey, exec func(context.Context, string, nostr.Filters) relayAnswer) {
	t.Helper()
	withTestFeedDB(t)
	savedCfg := config
	t.Cleanup(func() { config = savedCfg })
	config.ImportSeedRelays = []string{"wss://own-ok.example", "wss://own-quiet.example", "wss://own-dead1.example", "wss://own-dead2.example"}
	prev := relayPlan
	p := newRelayPlanner()
	p.exec = exec
	relayPlan = p
	t.Cleanup(func() { relayPlan = prev })
	prevDir := relayDir
	d := newRelayDirectory()
	d.readFrom = func() []string { return nil }
	mem := newMemDirStore()
	d.store = func() dirStore { return mem }
	d.statePath = func() string { return "/bench/relay_directory.json" }
	d.stateFs = func() afero.Fs { return nil }
	d.canFetch = func() bool { return false }
	d.isOwner = func(string) bool { return false }
	d.broadcast = nil
	relayDir = d
	t.Cleanup(func() { relayDir = prevDir })
	list := author.sign(t, nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: 500, Tags: nostr.Tags{
		{"r", "wss://a-dead.example"}, {"r", "wss://a-quiet.example"}, {"r", "wss://a-ok.example"},
	}})
	d.Capture(&list)
	time.Sleep(50 * time.Millisecond) // Capture files it in the background
}

// loadThread keeps loadPosts' budget: dead and never-EOSE relays end at
// their REQ's By, and what they sent is kept.
func TestLoadThreadKeepsItsTimeBudget(t *testing.T) {
	withLoadBudget(t, 150*time.Millisecond, 300*time.Millisecond)
	root, author, exec, _ := threadBenchSetup(t)
	withThreadBench(t, author, exec)
	start := time.Now()
	res := loadThread(context.Background(), root.ID, author.pk, "wss://hint.example")
	if took := time.Since(start); took > time.Second {
		t.Fatalf("took %s, budget 300 ms", took)
	}
	if len(res.Events) != 3 {
		t.Fatalf("%d events, want the note, the reply and the reaction", len(res.Events))
	}
	if res.Done {
		t.Fatal("done with relays that didn't answer")
	}
}

// LoadThread against the relays above at the real budget. Same file on
// master and the branch. Skipped unless NV_RELAYLOAD_BENCH=1.
func TestLoadThreadSlowRelaysBench(t *testing.T) {
	if os.Getenv("NV_RELAYLOAD_BENCH") == "" {
		t.Skip("set NV_RELAYLOAD_BENCH=1")
	}
	root, author, exec, reqs := threadBenchSetup(t)
	withThreadBench(t, author, exec)
	start := time.Now()
	res := loadThread(context.Background(), root.ID, author.pk, "wss://hint.example")
	t.Logf("LoadThread: %s, %d REQs, %d events, %d relays, done=%v",
		time.Since(start).Round(time.Millisecond), reqs.Load(), len(res.Events), res.Relays, res.Done)
}
