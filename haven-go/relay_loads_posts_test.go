package main

import (
	"context"
	"fmt"
	"slices"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

func articlesOf(t *testing.T, k testKey, n int, newest nostr.Timestamp) []*nostr.Event {
	t.Helper()
	out := make([]*nostr.Event, n)
	for i := range out {
		ev := k.sign(t, nostr.Event{Kind: nostr.KindArticle, CreatedAt: newest - nostr.Timestamp(i),
			Tags: nostr.Tags{{"d", fmt.Sprint("a", i)}}, Content: "article"})
		out[i] = &ev
	}
	return out
}

// loadAuthors loads any author set and kinds (A-X2): a second account's
// follows, the Articles feed. Follows' notes go to /feed, strangers' come
// back in Events, and only the asked kinds come at all.
func TestLoadAuthorsAnyAuthorsAndKinds(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	owner, friend, stranger := newTestKey(t), newTestKey(t), newTestKey(t)
	withOwnerFollowing(t, owner, friend.pk)
	config.FeedSyncRelays = []string{"wss://seed.example"}
	held := append(articlesOf(t, friend, 2, 100_000), articlesOf(t, stranger, 3, 100_000)...)
	held = append(held, notesOf(t, friend, 4, 100_000)...)
	withFakePlanner(t, &fakeRelays{held: map[string][]*nostr.Event{"wss://seed.example": held}})

	res := loadAuthors(context.Background(), loadPostsRequest{
		Authors: []string{friend.pk, stranger.pk}, Kinds: []int{nostr.KindArticle}, Until: 200_000,
	})
	if res.Error != "" || res.Stored != 2 || len(res.Events) != 3 {
		t.Fatalf("stored %d, events %d, err %q; want 2 friend articles stored, 3 stranger articles back", res.Stored, len(res.Events), res.Error)
	}
	for _, ev := range res.Events {
		if ev.PubKey != stranger.pk || ev.Kind != nostr.KindArticle {
			t.Fatalf("event back: kind %d from %s", ev.Kind, ev.PubKey[:8])
		}
	}
	if res.Oldest != 100_000-2 {
		t.Fatalf("oldest %d, want %d", res.Oldest, 100_000-2)
	}
	if !res.Done {
		t.Fatal("one short page from the only relay: want done")
	}
}

// A kind /feed doesn't take comes back in Events, even a follow's.
func TestLoadAuthorsOtherKindsComeBack(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	owner, friend := newTestKey(t), newTestKey(t)
	withOwnerFollowing(t, owner, friend.pk)
	config.FeedSyncRelays = []string{"wss://seed.example"}
	ev := friend.sign(t, nostr.Event{Kind: 30402, CreatedAt: 100_000, Tags: nostr.Tags{{"d", "x"}}})
	withFakePlanner(t, &fakeRelays{held: map[string][]*nostr.Event{"wss://seed.example": {&ev}}})

	res := loadAuthors(context.Background(), loadPostsRequest{Authors: []string{friend.pk}, Kinds: []int{30402}, Until: 200_000})
	if res.Stored != 0 || len(res.Events) != 1 {
		t.Fatalf("stored %d, events %d; want 0 and 1", res.Stored, len(res.Events))
	}
}

func TestLoadAuthorsChecksTheRequest(t *testing.T) {
	k := newTestKey(t)
	for name, req := range map[string]loadPostsRequest{
		"no authors":     {Until: 1},
		"bad pubkey":     {Authors: []string{"zz"}, Until: 1},
		"no until":       {Authors: []string{k.pk}},
		"ephemeral kind": {Authors: []string{k.pk}, Kinds: []int{20001}, Until: 1},
		"negative kind":  {Authors: []string{k.pk}, Kinds: []int{-1}, Until: 1},
		"profile kind":   {Authors: []string{k.pk}, Kinds: []int{0}, Until: 1},
		"follow list":    {Authors: []string{k.pk}, Kinds: []int{3}, Until: 1},
		"relay list":     {Authors: []string{k.pk}, Kinds: []int{10002}, Until: 1},
		"too many kinds": {Authors: []string{k.pk}, Kinds: slices.Repeat([]int{1}, loadPostsMaxKinds+1), Until: 1},
	} {
		if res := loadAuthors(context.Background(), req); res.Error == "" {
			t.Errorf("%s: no error", name)
		}
	}
	// Default scrolls differ by kinds, and an app's name can't reach the
	// engine's own scrolls.
	_, _, s1, _ := loadPostsRequest{Authors: []string{k.pk}, Until: 1}.normal()
	_, _, s2, _ := loadPostsRequest{Authors: []string{k.pk}, Kinds: []int{nostr.KindArticle}, Until: 1}.normal()
	_, _, s3, _ := loadPostsRequest{Authors: []string{k.pk}, Until: 1, Scroll: "following"}.normal()
	if s1 == s2 || s3 == "following" {
		t.Fatalf("scrolls %q %q %q", s1, s2, s3)
	}
}

// loadProfile pages older (A-X2 piece 3): each call from the last answer's
// oldest brings the next page, with nothing twice, until done.
func TestLoadProfilePagesByOldest(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	owner, friend := newTestKey(t), newTestKey(t)
	withOwnerFollowing(t, owner, friend.pk)
	config.ImportSeedRelays = []string{"wss://seed.example"}
	withFakePlanner(t, &fakeRelays{held: map[string][]*nostr.Event{"wss://seed.example": notesOf(t, friend, 250, 100_000)}})

	until, stored, countPages := nostr.Timestamp(200_000), 0, 0
	for page := 0; ; page++ {
		countPages++
		if page > 5 {
			t.Fatal("never done")
		}
		res := loadProfile(context.Background(), friend.pk, until)
		if res.Error != "" {
			t.Fatal(res.Error)
		}
		stored += res.Stored
		if res.Done {
			break
		}
		if res.Oldest == 0 || res.Oldest >= until {
			t.Fatalf("page %d: oldest %d, until %d", page, res.Oldest, until)
		}
		until = res.Oldest
	}
	if pages := countPages; pages < 2 {
		t.Fatalf("%d pages, want 2+", pages)
	}
	if stored != 250 {
		t.Fatalf("stored %d, want 250", stored)
	}
}

// relayListsFor says when each list was made (A-X2 piece 2).
func TestRelayListsForSaysCreatedAt(t *testing.T) {
	d := withTestRelayDir(t, nil)
	d.canFetch = func() bool { return false }
	k := newTestKey(t)
	l := k.sign(t, nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: 500, Tags: nostr.Tags{{"r", "wss://w.example"}}})
	dm := k.sign(t, nostr.Event{Kind: kindDMRelayList, CreatedAt: 700, Tags: nostr.Tags{{"relay", "wss://dm.example"}}})
	d.Capture(&l)
	d.Capture(&dm)
	for i := 0; ; i++ {
		got := relayListsFor(context.Background(), []string{k.pk})[k.pk]
		if got.CreatedAt == 500 && got.DMCreatedAt == 700 {
			break
		}
		if i > 100 {
			t.Fatalf("got %+v", got)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// A note two relays send comes back once (Tron, #3530 should-fix).
func TestLoadAuthorsEventsHaveNoRepeats(t *testing.T) {
	withTestFeedDB(t)
	withTestRelayDir(t, nil).canFetch = func() bool { return false }
	owner, stranger := newTestKey(t), newTestKey(t)
	withOwnerFollowing(t, owner)
	config.FeedSyncRelays = []string{"wss://a.example", "wss://b.example"}
	arts := articlesOf(t, stranger, 3, 100_000)
	withFakePlanner(t, &fakeRelays{held: map[string][]*nostr.Event{"wss://a.example": arts, "wss://b.example": arts}})

	res := loadAuthors(context.Background(), loadPostsRequest{Authors: []string{stranger.pk}, Kinds: []int{nostr.KindArticle}, Until: 200_000})
	if len(res.Events) != 3 {
		t.Fatalf("%d events, want 3", len(res.Events))
	}
}
