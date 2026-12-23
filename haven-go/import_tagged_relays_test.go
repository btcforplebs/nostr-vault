package main

import (
	"context"
	"maps"
	"slices"
	"sync"
	"testing"

	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/pkg/wot"
)

// Old replies, zaps and messages: a box asks the import list plus the owner's
// own read and DM relays, once each; the apps ask the import list alone, as
// before (their import list already holds the read relays). Both ways in are
// run: the import cycle's tagged step and the "replies" job.
func TestTaggedImportRelaysBoxOnly(t *testing.T) {
	const seed, shared, down = "wss://seed.example", "wss://shared.example", "wss://down.example"
	const read, both, dm = "wss://read.example", "wss://both.example", "wss://dm.example"
	owner, outbox := jobsSetup(t, 30, seed, shared, down)
	seedsAnswer(t, seed, shared) // down fails the connect check
	jobsEnsureSeeds()
	pool = nil // nothing is dialled: importPage below stands in for every relay
	inbox, chat := newTestBackend(t, "inbox"), newTestBackend(t, "chat")
	for _, db := range []DBBackend{inbox, chat} {
		if err := db.Init(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(db.Close)
	}
	savedInbox, savedChat := inboxDB, chatDB
	inboxDB, chatDB = inbox, chat
	t.Cleanup(func() { inboxDB, chatDB = savedInbox, savedChat })
	wot.MarkReady(wot.NewCycle(), stubWot{allow: true})

	// Every relay holds the same reply; the read relay
	// also holds one nobody else has.
	stranger := newTestKey(t)
	everywhere := stranger.sign(t, nostr.Event{Kind: nostr.KindTextNote, Content: "hi", Tags: nostr.Tags{{"p", owner.pk}}})
	onlyRead := stranger.sign(t, nostr.Event{Kind: nostr.KindTextNote, Content: "only here", Tags: nostr.Tags{{"p", owner.pk}}})
	var mu sync.Mutex
	asked := map[string]int{} // relay -> first pages of the replies filter
	prev := importPage
	importPage = func(_ context.Context, url string, f nostr.Filter) ([]*nostr.Event, bool) {
		if f.Until != nil || !f.Matches(&everywhere) {
			return nil, true
		}
		mu.Lock()
		asked[url]++
		mu.Unlock()
		if url == read {
			return []*nostr.Event{&everywhere, &onlyRead}, true
		}
		return []*nostr.Event{&everywhere}, true
	}
	t.Cleanup(func() { importPage = prev })

	check := func(name string, box bool, stored int, want ...string) {
		t.Helper()
		config.BlastrFromOwnerList = box
		for way, run := range map[string]func(){
			"cycle": func() { importTaggedNotes(context.Background()) },
			"job":   func() { runJobAndWait(t, context.Background(), jobReplies, false) },
		} {
			mu.Lock()
			clear(asked)
			mu.Unlock()
			run()
			mu.Lock()
			got := slices.Sorted(maps.Keys(asked))
			for url, n := range asked {
				if n != 1 {
					t.Errorf("%s, %s: %s asked %d times", name, way, url, n)
				}
			}
			mu.Unlock()
			if w := slices.Sorted(slices.Values(want)); !slices.Equal(got, w) {
				t.Errorf("%s, %s: asked %v, want %v", name, way, got, w)
			}
		}
		if n := count(t, inbox, stranger.pk); n != stored {
			t.Errorf("%s: %d replies stored, want %d", name, n, stored)
		}
	}

	check("box, no relay list", true, 1, seed, shared)

	for _, ev := range []nostr.Event{
		{Kind: nostr.KindRelayListMetadata, CreatedAt: 100, Tags: nostr.Tags{
			{"r", "wss://Shared.Example/"}, {"r", read, "read"}, {"r", read + "/", "read"}, {"r", both},
			{"r", down, "read"}, {"r", "wss://write.example", "write"}, {"r", "ws://192.168.1.5:4869"},
		}},
		{Kind: nostr.KindDMRelayList, CreatedAt: 100, Tags: nostr.Tags{{"relay", dm}, {"relay", read}}},
	} {
		signed := owner.sign(t, ev)
		if err := outbox.SaveEvent(context.Background(), &signed); err != nil {
			t.Fatal(err)
		}
	}
	// The apps never set the box's setting: same list stored, nothing added.
	check("app", false, 1, seed, shared)
	check("box", true, 2, seed, shared, read, both, dm)
	if got := importRelays(); !slices.Equal(got, []string{seed, shared}) {
		t.Errorf("the import list itself changed: %v", got)
	}
}
