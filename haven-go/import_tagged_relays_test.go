package main

import (
	"context"
	"maps"
	"slices"
	"strings"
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
	const held = "wss://held.example"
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
	importPage = func(ctx context.Context, url string, f nostr.Filter) ([]*nostr.Event, bool) {
		if url == held {
			return prev(ctx, url, f)
		}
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

	// From here held goes through the real pool: its dial gate refuses it, so
	// nothing is dialled for it either.
	pctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	pool = nostr.NewSimplePool(pctx, poolDialGate())
	relayStatuses.rateLimited(nostr.NormalizeURL(held))
	t.Cleanup(func() { relayStatuses.liftRateLimit(held) })
	if !relayHeld(held) {
		t.Fatal("held relay is not on hold")
	}

	for _, ev := range []nostr.Event{
		{Kind: nostr.KindRelayListMetadata, CreatedAt: 100, Tags: nostr.Tags{
			{"r", "wss://Shared.Example/"}, {"r", read, "read"}, {"r", read + "/", "read"}, {"r", both},
			{"r", down, "read"}, {"r", "wss://write.example", "write"}, {"r", "ws://192.168.1.5:4869"},
			{"r", "wss://192.168.1.5"}, {"r", "wss://[::1]"}, {"r", "wss://nas.local"},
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

	// A relay on hold can't be asked, and neither way in may then call the
	// import done. The live inbox still leaves it out.
	withHeld := owner.sign(t, nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: 200, Tags: nostr.Tags{{"r", held, "read"}}})
	if err := outbox.SaveEvent(context.Background(), &withHeld); err != nil {
		t.Fatal(err)
	}
	runJobAndWait(t, context.Background(), jobReplies, false)
	if j := readJobs(t).job(jobReplies); j.Status != jobPartial || !slices.ContainsFunc(j.Unread, func(u jobRange) bool { return u.Relay == held }) {
		t.Errorf("job with a held relay: %s, unread %+v; want partial with %s unread", j.Status, j.Unread, held)
	}
	o := newImportOutcome()
	currentImport.Store(o)
	t.Cleanup(func() { currentImport.Store(nil) })
	importTaggedNotes(context.Background())
	if status, reason := o.status(); status != "partial" || !strings.Contains(reason, "tagged_") {
		t.Errorf("cycle with a held relay: %s %s, want partial", status, reason)
	}
	if live := accountInboxRelays(context.Background(), []string{owner.pk}, nil); slices.Contains(live, held) {
		t.Errorf("the live inbox asks a held relay: %v", live)
	}
}

// Five of the owner's relays at most, two places kept for DM relays; places
// one kind doesn't need go to the other. Private addresses never count.
func TestImportInboxRelaysKeepRoomForDMs(t *testing.T) {
	lists := func(reads, dms []string) map[int]*nostr.Event {
		out := map[int]*nostr.Event{nostr.KindRelayListMetadata: {}, nostr.KindDMRelayList: {}}
		for _, r := range reads {
			ev := out[nostr.KindRelayListMetadata]
			ev.Tags = append(ev.Tags, nostr.Tag{"r", r})
		}
		for _, r := range dms {
			ev := out[nostr.KindDMRelayList]
			ev.Tags = append(ev.Tags, nostr.Tag{"relay", r})
		}
		return out
	}
	const r1, r2, r3, r4, r5, r6 = "wss://r1.example", "wss://r2.example", "wss://r3.example", "wss://r4.example", "wss://r5.example", "wss://r6.example"
	const d1, d2, d3, d4 = "wss://d1.example", "wss://d2.example", "wss://d3.example", "wss://d4.example"
	reads := []string{r1, r2, r3, r4, r5, r6}
	private := []string{"wss://192.168.1.5", "wss://10.0.0.2:7777", "wss://[::1]", "wss://[fd00::1]", "wss://127.0.0.1", "wss://localhost", "wss://nas.local", "ws://r9.example"}
	for _, c := range []struct {
		name             string
		reads, dms, want []string
	}{
		{"long lists", reads, []string{d1, d2, d3}, []string{d1, d2, r1, r2, r3}},
		{"one DM relay", reads, []string{d1}, []string{d1, r1, r2, r3, r4}},
		{"no DM relays", reads, nil, []string{r1, r2, r3, r4, r5}},
		{"few read relays", []string{r1}, []string{d1, d2, d3, d4}, []string{d1, d2, r1, d3, d4}},
		{"in both lists", []string{r1, d1}, []string{d1}, []string{d1, r1}},
		{"already on the import list", []string{"wss://Seed.example/", r1}, []string{"wss://seed.example"}, []string{r1}},
		{"private addresses", append(slices.Clone(private), r1), append(slices.Clone(private), d1), []string{d1, r1}},
		{"no lists", nil, nil, nil},
	} {
		if got := pickImportInboxRelays(lists(c.reads, c.dms), []string{"wss://seed.example"}); !slices.Equal(got, c.want) {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
	if got := pickImportInboxRelays(nil, nil); len(got) != 0 {
		t.Errorf("no relay lists at all: %v", got)
	}
}
