package main

import (
	"context"
	"slices"
	"strings"
	"testing"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

const day = nostr.Timestamp(86400)

// roundFixture is a dmFixture with one round's NIP-77 half over two relays:
// dms, read for the inbox only, and seed, which also syncs your own events.
func roundFixture(t *testing.T) (f dmFixture, dms, seed *fakeMac, rejects *tempRejects, run func()) {
	skipWithoutSockets(t)
	f = newDMFixture(t)
	fs = afero.NewMemMapFs()
	dms, seed = newFakeMac(t, true, 0), newFakeMac(t, true, 0)
	rejects = &tempRejects{}
	c := catchupSync{
		inbox: &inboxNegStore{
			inbox: eventstore.RelayWrapper{Store: inboxDB}, chat: eventstore.RelayWrapper{Store: chatDB},
			tombs: newTestTombs(t), rejects: rejects, notifier: &batchNotifier{},
		},
		outbox: &outboxNegStore{outbox: eventstore.RelayWrapper{Store: outboxDB}, tombs: newTestTombs(t)},
		pTags:  []string{f.a},
		since:  nostr.Now() - 30*day,
		isSeed: func(url string) bool { return url == seed.url },
	}
	run = func() {
		t.Helper()
		never := func(relays []string) bool { t.Errorf("plain pull from %v", relays); return true }
		answered, pulled := catchupOrder(f.ctx, []string{dms.url, seed.url}, catchupPulls{
			ownerNeg: func(rs []string) ([]string, []string) { return c.ownerEvents(f.ctx, rs) },
			inboxNeg: func(rs []string) []string { return c.inboxEvents(f.ctx, rs) },
			owner:    never, inbox: never,
			recheck: func() { rejects.reevaluate(rejectRecheck(f.ctx)) },
		})
		if !answered || pulled {
			t.Errorf("answered %v pulled %v, want true false", answered, pulled)
		}
	}
	return f, dms, seed, rejects, run
}

func holds(t *testing.T, db DBBackend, ev *nostr.Event) bool {
	t.Helper()
	got, err := eventstore.RelayWrapper{Store: db}.QuerySync(context.Background(), nostr.Filter{IDs: []string{ev.ID}})
	if err != nil {
		t.Fatal(err)
	}
	return len(got) == 1
}

// The vault was off for days. Their kind 4 and the message you wrote them from
// another app wait on different relays, theirs on the one read first.
func TestOneRoundBringsYourMessageAndTheirAnswer(t *testing.T) {
	f, dms, seed, _, run := roundFixture(t)
	theirs := dm(t, f.sSK, f.a, nostr.Now()-4*day, "answer")
	spam := dm(t, nostr.GeneratePrivateKey(), f.a, nostr.Now()-4*day, "buy now")
	save(t, dms.store.Store, theirs)
	save(t, dms.store.Store, spam)
	save(t, seed.store.Store, dm(t, f.aSK, f.stranger, nostr.Now()-5*day, "mine"))
	run()
	if !holds(t, inboxDB, theirs) {
		t.Error("their answer is not in the inbox after one round")
	}
	if holds(t, inboxDB, spam) {
		t.Error("an unanswered stranger's kind 4 was stored")
	}
}

// Refused in an earlier round and saved across a restart: your message
// arriving later brings theirs back, once.
func TestAnEarlierRefusalIsLiftedByYourMessage(t *testing.T) {
	f, dms, seed, rejects, run := roundFixture(t)
	theirs := dm(t, f.sSK, f.a, nostr.Now()-4*day, "answer")
	save(t, dms.store.Store, theirs)
	run()
	if _, ok := rejects.m.Load(theirs.ID); !ok || holds(t, inboxDB, theirs) {
		t.Fatal("a stranger's kind 4 was not refused")
	}
	// Through the state file.
	state := openSyncState(fs, "state.json")
	state.keepRejects(rejects)
	state.save()
	rejects.m.Clear()
	openSyncState(fs, "state.json").loadRejects(rejects, nostr.Now()-30*day)
	if v, ok := rejects.m.Load(theirs.ID); !ok || v.(rejectEntry).kind != nostr.KindEncryptedDirectMessage {
		t.Fatal("the refusal or its kind was lost in the state file")
	}
	save(t, seed.store.Store, dm(t, f.aSK, f.stranger, nostr.Now()-3*day, "mine"))
	run()
	if !holds(t, inboxDB, theirs) {
		t.Error("their message is still hidden after yours arrived")
	}
}

func TestRecheckAsksTheSameAsTheGate(t *testing.T) {
	f := newDMFixture(t)
	now := nostr.Now()
	save(t, outboxDB, dm(t, f.aSK, f.stranger, now-60, "mine"))
	entry := func(kind int, accounts ...string) rejectEntry {
		return rejectEntry{ts: now, pubkey: f.stranger, accounts: accounts, kind: kind}
	}
	for _, tc := range []struct {
		name string
		e    rejectEntry
		want bool
	}{
		{"their kind 4 to you", entry(4, f.a), true},
		{"saved before kinds were", entry(0, f.a), true},
		{"their note", entry(1, f.a), false},
		{"to your other account", entry(4, f.b), false},
		{"to none of your accounts", entry(4), false},
	} {
		if got := rejectRecheck(f.ctx)(tc.e); got != tc.want {
			t.Errorf("%s: %v, want %v", tc.name, got, tc.want)
		}
	}
	config.BlacklistedPubKeys[f.stranger] = struct{}{}
	if rejectRecheck(f.ctx)(entry(4, f.a)) {
		t.Error("blocked: let back in")
	}
}

// Your events come first on the plain path too, and a relay whose sync fails
// joins it.
func TestCatchupOrder(t *testing.T) {
	var did []string
	step := func(s string) func([]string) bool {
		return func(rs []string) bool { did = append(did, s+":"+strings.Join(rs, "+")); return true }
	}
	p := catchupPulls{owner: step("owner"), inbox: step("inbox"), recheck: func() { did = append(did, "recheck") }}
	relays := []string{"a", "b", "c"}
	if answered, pulled := catchupOrder(context.Background(), relays, p); !answered || !pulled {
		t.Error("plain round: want answered and pulled")
	}
	if want := []string{"owner:a+b+c", "recheck", "inbox:a+b+c"}; !slices.Equal(did, want) {
		t.Errorf("without NIP-77: %v, want %v", did, want)
	}
	did = nil
	p.ownerNeg = func([]string) ([]string, []string) {
		did = append(did, "ownerNeg")
		return []string{"a", "b"}, []string{"c"}
	}
	p.inboxNeg = func([]string) []string { did = append(did, "inboxNeg"); return []string{"b"} }
	catchupOrder(context.Background(), relays, p)
	if want := []string{"ownerNeg", "owner:c", "recheck", "inboxNeg", "owner:b", "recheck", "inbox:c+b"}; !slices.Equal(did, want) {
		t.Errorf("with NIP-77: %v, want %v", did, want)
	}
	p.owner = func([]string) bool { return false }
	if answered, _ := catchupOrder(context.Background(), relays, p); answered {
		t.Error("no relay answered for your own events, but the round counts as answered")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if answered, _ := catchupOrder(ctx, relays, p); answered {
		t.Error("a round cut short counts as answered")
	}
}

// Anyone can send you wraps that also name your contact. However many, your
// own copy behind them still counts.
func TestWrapsNamingBothDoNotHideYourAnswer(t *testing.T) {
	f := newDMFixture(t)
	now := nostr.Now()
	wrap := func(at nostr.Timestamp, tags ...nostr.Tag) {
		ev := &nostr.Event{Kind: nostr.KindGiftWrap, CreatedAt: at, Tags: tags}
		ev.Sign(nostr.GeneratePrivateKey())
		save(t, chatDB, ev)
	}
	theirs := dm(t, f.sSK, f.a, now, "hi")
	for i := range 1100 { // several pages, 600 of them in one second
		wrap(now-nostr.Timestamp(max(0, i-600)), nostr.Tag{"p", f.a}, nostr.Tag{"p", f.stranger})
	}
	if classifyInboxEvent(f.ctx, theirs).accept {
		t.Fatal("wraps from others let a stranger in")
	}
	wrap(now-3600, nostr.Tag{"p", f.stranger})
	if !classifyInboxEvent(f.ctx, theirs).accept {
		t.Fatal("your own copy was not found behind them")
	}
}
