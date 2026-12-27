package main

import (
	"context"
	"slices"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/pkg/wot"
)

// dmFixture is a vault with two accounts, a and b, and nobody in their webs
// but friend (in a's), over real stores.
type dmFixture struct {
	aSK, sSK               string
	a, b, stranger, friend string
	ctx                    context.Context
}

func newDMFixture(t *testing.T) dmFixture {
	t.Helper()
	f := dmFixture{aSK: nostr.GeneratePrivateKey(), sSK: nostr.GeneratePrivateKey(), b: hexid('b'), friend: hexid('c'), ctx: context.Background()}
	f.a, _ = nostr.GetPublicKey(f.aSK)
	f.stranger, _ = nostr.GetPublicKey(f.sSK)
	prevCfg, prevOut, prevIn, prevChat := config, outboxDB, inboxDB, chatDB
	t.Cleanup(func() { config, outboxDB, inboxDB, chatDB = prevCfg, prevOut, prevIn, prevChat })
	setupSyncConfig(f.a)
	config.WhitelistedPubKeys[f.b] = struct{}{}
	wot.MarkReady(wot.NewCycle(), stubWot{webs: map[string]map[string]bool{f.a: {f.friend: true}, f.b: {}}})
	open := func(name string) DBBackend {
		db := newTestBackend(t, name)
		if err := db.Init(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(db.Close)
		return db
	}
	outboxDB, inboxDB, chatDB = open("outbox"), open("inbox"), open("chat")
	return f
}

func dm(t *testing.T, sk, to string, at nostr.Timestamp, content string) *nostr.Event {
	t.Helper()
	ev := &nostr.Event{Kind: nostr.KindEncryptedDirectMessage, CreatedAt: at, Content: content, Tags: nostr.Tags{{"p", to}}}
	if err := ev.Sign(sk); err != nil {
		t.Fatal(err)
	}
	return ev
}

func save(t *testing.T, db interface {
	SaveEvent(context.Context, *nostr.Event) error
}, ev *nostr.Event) {
	t.Helper()
	if err := db.SaveEvent(context.Background(), ev); err != nil {
		t.Fatal(err)
	}
}

func TestKind4FromSomeoneYouWroteToIsKept(t *testing.T) {
	now := nostr.Now()
	f := newDMFixture(t)
	theirs := dm(t, f.sSK, f.a, now, "hi")
	if c := classifyInboxEvent(f.ctx, theirs); c.accept || c.reason != rejectNotInWot {
		t.Fatalf("a stranger's kind 4: %+v, want refused, and not for good", c)
	}
	save(t, outboxDB, dm(t, f.aSK, f.stranger, now-60, "hello"))
	if c := classifyInboxEvent(f.ctx, theirs); !c.accept || !c.notify || c.recipient != f.a {
		t.Fatalf("a kind 4 from someone you wrote to: %+v, want kept and notified", c)
	}
	// What they sent before your message is kept, silently.
	if c := classifyInboxEvent(f.ctx, dm(t, f.sSK, f.a, now-120, "first")); !c.accept || c.notify {
		t.Fatalf("a kind 4 you already answered: %+v, want kept without a notification", c)
	}
	// The other account has not written to them.
	if c := classifyInboxEvent(f.ctx, dm(t, f.sSK, f.b, now, "hi b")); c.accept {
		t.Fatalf("account B never wrote to them: %+v", c)
	}
	// Only DMs: a note merely tagging you is still a stranger's.
	if c := classifyInboxEvent(f.ctx, gateNote('1', f.stranger, nostr.Tag{"p", f.a})); c.accept {
		t.Fatalf("a stranger's note: %+v", c)
	}
	// A block wins.
	config.BlacklistedPubKeys[f.stranger] = struct{}{}
	if c := classifyInboxEvent(f.ctx, theirs); c.accept || c.reason != rejectBlacklist {
		t.Fatalf("blocked: %+v", c)
	}
}

func TestOnlyYourOwnWrapsCountAsWrittenTo(t *testing.T) {
	now := nostr.Now()
	f := newDMFixture(t)
	theirs := dm(t, f.sSK, f.a, now, "hi")
	wrap := func(tags ...nostr.Tag) *nostr.Event {
		ev := &nostr.Event{Kind: nostr.KindGiftWrap, CreatedAt: now - 3600, Tags: tags}
		ev.Sign(nostr.GeneratePrivateKey())
		return ev
	}
	// Anyone can send you a wrap that names a stranger as well.
	save(t, chatDB, wrap(nostr.Tag{"p", f.a}, nostr.Tag{"p", f.stranger}))
	// And a kind 4 naming you both is not yours unless you signed it.
	save(t, outboxDB, dm(t, nostr.GeneratePrivateKey(), f.stranger, now-60, "not me"))
	if classifyInboxEvent(f.ctx, theirs).accept {
		t.Fatal("a stranger was let in by a message you did not write")
	}
	save(t, chatDB, wrap(nostr.Tag{"p", f.stranger}))
	if !classifyInboxEvent(f.ctx, theirs).accept {
		t.Fatal("answered over NIP-17, their kind 4 is still refused")
	}
}

// A relay sends stored events newest first: their answer, your message, their
// first message. All of theirs must end up stored.
func TestTheirAnswerArrivingBeforeYourMessageIsKept(t *testing.T) {
	now := nostr.Now()
	f := newDMFixture(t)
	var s strangerDMs
	take := func(ev *nostr.Event) {
		s.take(f.ctx, nostr.RelayEvent{Event: ev}, func(ev nostr.RelayEvent) {
			processInboxEvent(f.ctx, ev, eventstore.RelayWrapper{Store: inboxDB}, eventstore.RelayWrapper{Store: chatDB}, nil, &tempRejects{}, false)
		})
	}
	other := dm(t, nostr.GeneratePrivateKey(), f.a, now, "buy now")
	answer, first := dm(t, f.sSK, f.a, now-10, "answer"), dm(t, f.sSK, f.a, now-30, "first")
	for _, ev := range []*nostr.Event{other, answer, dm(t, f.aSK, f.stranger, now-20, "mine"), first} {
		take(ev)
	}
	got, err := eventstore.RelayWrapper{Store: inboxDB}.QuerySync(f.ctx, nostr.Filter{Kinds: []int{4}, Tags: nostr.TagMap{"p": {f.a}}})
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, ev := range got {
		ids = append(ids, ev.ID)
	}
	if len(ids) != 2 || !slices.Contains(ids, answer.ID) || !slices.Contains(ids, first.ID) {
		t.Fatalf("inbox holds %d kind 4s, want their two and not the unanswered stranger's", len(ids))
	}
	if len(s.held) != 1 {
		t.Fatalf("%d held, want the unanswered stranger's only", len(s.held))
	}
	for range strangerDMsMax + 5 {
		take(dm(t, nostr.GeneratePrivateKey(), f.a, now, "spam"))
	}
	if len(s.held) != strangerDMsMax {
		t.Fatalf("%d held, want at most %d", len(s.held), strangerDMsMax)
	}
}

// Each DM kind is asked for by one live subscription, from two days back.
func TestLiveDMsAreAskedForOnceAndTwoDaysBack(t *testing.T) {
	since := nostr.Timestamp(time.Now().Unix())
	main := inboxLiveFilter([]string{"a"}, &since)
	dms := liveDMFilters([]string{"a"}, since)
	for _, k := range inboxTaggedKinds {
		if slices.Contains(main.Kinds, k) == slices.Contains(dms[0].Kinds, k) {
			t.Errorf("kind %d is in both live subscriptions, or in neither", k)
		}
	}
	if !slices.Contains(inboxTaggedFilter(nil, nil).Kinds, nostr.KindEncryptedDirectMessage) {
		t.Error("the catch-up filter lost kind 4")
	}
}
