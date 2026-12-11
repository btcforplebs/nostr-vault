package main

import (
	"context"
	"fmt"
	"slices"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// Tron's #3516 review: the fixes each get a test here.

// withOwnerFollowing makes owner the vault's owner, following follows.
func withOwnerFollowing(t *testing.T, owner testKey, follows ...string) {
	t.Helper()
	savedCfg, savedDB := config, outboxDB
	t.Cleanup(func() { config, outboxDB = savedCfg, savedDB })
	config.OwnerPubKey = owner.pk
	db := newTestBackend(t, "outbox")
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	outboxDB = db
	var tags nostr.Tags
	for _, pk := range follows {
		tags = append(tags, nostr.Tag{"p", pk})
	}
	k3 := owner.sign(t, nostr.Event{Kind: nostr.KindFollowList, CreatedAt: 1000, Tags: tags})
	if err := db.SaveEvent(context.Background(), &k3); err != nil {
		t.Fatal(err)
	}
}

// Must-fix 1: two asks merged into one capped filter each get part of one
// full page. Neither is done: the relay has more for both.
func TestMergedFullFilterKeepsEachAskGoing(t *testing.T) {
	a, b := newTestKey(t), newTestKey(t)
	fr := &fakeRelays{held: map[string][]*nostr.Event{
		"wss://x.example": slices.Concat(notesOf(t, a, 150, 100_000), notesOf(t, b, 150, 100_000)),
	}}
	p := newRelayPlanner()
	p.exec = fr.exec
	p.after = func(_ time.Duration, f func()) { time.AfterFunc(20*time.Millisecond, f) }
	u := nostr.Timestamp(200_000)
	ask := func(pk string) planAsk {
		return planAsk{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1}, Authors: []string{pk}, Limit: 100, Until: &u}}
	}
	got := p.AskAll(context.Background(), []planAsk{ask(a.pk), ask(b.pk)})
	if len(fr.reqs) != 1 {
		t.Fatalf("%d REQs, want 1 merged", len(fr.reqs))
	}
	for i, ans := range got {
		if len(ans.Events) != 50 {
			t.Fatalf("ask %d: %d events, want its 50 of the shared 100", i, len(ans.Events))
		}
		if ans.Page == nil {
			t.Fatalf("ask %d: no page", i)
		}
		done, next := nextCursor(100, &u, *ans.Page)
		if done {
			t.Fatalf("ask %d: marked done after a full merged page", i)
		}
		if *next != 99_951 {
			t.Fatalf("ask %d: next until %d, want 99951 (the full page's oldest)", i, *next)
		}
	}
}

// A merged filter that came back short leaves each ask's own short page.
func TestMergedShortFilterIsDone(t *testing.T) {
	a, b := newTestKey(t), newTestKey(t)
	fr := &fakeRelays{held: map[string][]*nostr.Event{
		"wss://x.example": slices.Concat(notesOf(t, a, 10, 100_000), notesOf(t, b, 10, 100_000)),
	}}
	p := newRelayPlanner()
	p.exec = fr.exec
	p.after = func(_ time.Duration, f func()) { time.AfterFunc(20*time.Millisecond, f) }
	ask := func(pk string) planAsk {
		return planAsk{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1}, Authors: []string{pk}, Limit: 100}}
	}
	for i, ans := range p.AskAll(context.Background(), []planAsk{ask(a.pk), ask(b.pk)}) {
		if done, _ := nextCursor(100, nil, *ans.Page); !done {
			t.Fatalf("ask %d not done on a short page", i)
		}
	}
}

// Must-fix 3, Tron's example: coverage 1, a:[x,y] b:[x] c:[x] d:[y]. Pass 1
// asked x for a,b,c and y for d. x fails: a is asked of y (asked already,
// but not for a); b and c have nowhere else.
func TestReplanAsksAnAskedRelayForWhatItWasNotAsked(t *testing.T) {
	x, y := "wss://x.example", "wss://y.example"
	env := routeEnv{Lists: map[string]RelayLists{
		"a": {Pubkey: "a", Write: []string{x, y}},
		"b": {Pubkey: "b", Write: []string{x}},
		"c": {Pubkey: "c", Write: []string{x}},
		"d": {Pubkey: "d", Write: []string{y}},
	}}
	asked := map[string]map[string]bool{}
	noteAsked(asked, x, []string{"a", "b", "c"})
	noteAsked(asked, y, []string{"d"})
	again, unreached := replanFailed(env, map[string][]string{x: {"a", "b", "c"}}, asked, postsOptions{Coverage: 1})
	if len(again) != 1 || !slices.Equal(again[y], []string{"a"}) {
		t.Fatalf("again %v, want y:[a]", again)
	}
	if !slices.Equal(unreached, []string{"b", "c"}) {
		t.Fatalf("unreached %v, want [b c]", unreached)
	}
}

// Two failed relays: neither is a re-plan target for the other's authors.
func TestReplanLeavesEveryFailedRelayOut(t *testing.T) {
	x, y := "wss://x.example", "wss://y.example"
	env := routeEnv{Lists: map[string]RelayLists{
		"a": {Pubkey: "a", Write: []string{x, y}},
	}}
	asked := map[string]map[string]bool{}
	noteAsked(asked, x, []string{"a"})
	noteAsked(asked, y, []string{"a"})
	again, unreached := replanFailed(env, map[string][]string{x: {"a"}, y: {"a"}}, asked, postsOptions{Coverage: 2})
	if len(again) != 0 || !slices.Equal(unreached, []string{"a"}) {
		t.Fatalf("again %v unreached %v, want none and [a]", again, unreached)
	}
}

// Must-fix 2: what the Loader writes passes /feed's write rules.
func TestStoreLoadedKeepsFeedWriteRules(t *testing.T) {
	withTestFeedDB(t)
	k := newTestKey(t)
	ok := k.sign(t, nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "fine"})
	future := k.sign(t, nostr.Event{Kind: 1, CreatedAt: nostr.Now() + 3600, Content: "from the future"})
	media := k.sign(t, nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "data:image/png;base64,iVBORw0KGgo="})
	dm := k.sign(t, nostr.Event{Kind: 4, CreatedAt: nostr.Now(), Content: "not a feed kind"})
	if n := storeLoaded(context.Background(), []*nostr.Event{&ok, &future, &media, &dm}); n != 1 {
		t.Fatalf("stored %d, want only the plain note", n)
	}
}

// Must-fix 2: a thread's strangers come back in Events but aren't written
// to /feed; the follows' replies are.
func TestLoadThreadStoresOnlyFollows(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	owner, author, friend, stranger := newTestKey(t), newTestKey(t), newTestKey(t), newTestKey(t)
	withOwnerFollowing(t, owner, friend.pk)
	root := author.sign(t, nostr.Event{Kind: 1, CreatedAt: 1000, Content: "root"})
	r1 := friend.sign(t, nostr.Event{Kind: 1, CreatedAt: 1001, Content: "friend", Tags: nostr.Tags{{"e", root.ID}}})
	r2 := stranger.sign(t, nostr.Event{Kind: 1, CreatedAt: 1002, Content: "stranger", Tags: nostr.Tags{{"e", root.ID}}})
	fr := &fakeRelays{held: map[string][]*nostr.Event{"wss://hint.example": {&root, &r1, &r2}}}
	withFakePlanner(t, fr)
	res := loadThread(context.Background(), root.ID, author.pk, "wss://hint.example")
	if len(res.Events) != 3 {
		t.Fatalf("%d events, want all 3", len(res.Events))
	}
	if res.Stored != 1 {
		t.Fatalf("stored %d, want the friend's reply only", res.Stored)
	}
}

// Should-fix 4: one short answer while another relay is silent is not
// complete; every relay short is.
func TestFetchFromRelaysCompleteNeedsEveryRelay(t *testing.T) {
	prev := warmRelayInfo
	warmRelayInfo = func(string) {}
	t.Cleanup(func() { warmRelayInfo = prev })
	k := newTestKey(t)
	withPagingRelays(t, map[string]*pagingRelay{
		"wss://a.example": {held: notesOf(t, k, 2, 1000)},
		"wss://b.example": {held: notesOf(t, k, 1, 1000)},
	})
	f := nostr.Filter{Authors: []string{k.pk}, Limit: 10}
	got := fetchFromRelays(context.Background(), []string{"wss://a.example", "wss://down.example"}, f)
	if !got.Answered || got.Complete {
		t.Fatalf("answered %v complete %v, want true/false with one relay down", got.Answered, got.Complete)
	}
	got = fetchFromRelays(context.Background(), []string{"wss://a.example", "wss://b.example"}, f)
	if !got.Complete {
		t.Fatal("every relay short: want complete")
	}
	f.Limit = 2 // a's page is full now
	if got = fetchFromRelays(context.Background(), []string{"wss://a.example", "wss://b.example"}, f); got.Complete {
		t.Fatal("a full page counted as complete")
	}
}

// Should-fix 6: the scrolls kept are bounded.
func TestLoadBooksAreBounded(t *testing.T) {
	base := fmt.Sprintf("bound-%d-", time.Now().UnixNano())
	for i := range loadBooksMax + 20 {
		bookFor(fmt.Sprint(base, i), 1000)
	}
	loadBooks.Lock()
	n := len(loadBooks.m)
	loadBooks.Unlock()
	if n > loadBooksMax {
		t.Fatalf("%d books kept, want at most %d", n, loadBooksMax)
	}
}
