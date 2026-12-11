package main

import (
	"context"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The browser build's feed prune keeps the feed window and nothing else:
// /feed notes past FEED_SYNC_WINDOW_DAYS + 1 go, a note inside it stays, and
// an old note in outbox, inbox or chat is never touched.
func TestWebFeedPruneKeepsTheWindowAndOnlyTouchesTheFeed(t *testing.T) {
	prevCfg, prevFeed, prevOutbox, prevInbox, prevChat := config, feedDB, outboxDB, inboxDB, chatDB
	t.Cleanup(func() {
		config, feedDB, outboxDB, inboxDB, chatDB = prevCfg, prevFeed, prevOutbox, prevInbox, prevChat
		feedCompact.Lock()
		feedCompact.last = time.Time{}
		feedCompact.Unlock()
	})
	config.FeedSyncWindowDays = 7
	k := newTestKey(t)
	open := func() DBBackend {
		db := openPhoneFeed(t, t.TempDir())
		t.Cleanup(db.Close)
		return db
	}
	feedDB, outboxDB, inboxDB, chatDB = open(), open(), open(), open()

	day := nostr.Timestamp(86400)
	now := nostr.Now()
	note := func(at nostr.Timestamp, s string) nostr.Event {
		return k.sign(t, nostr.Event{Kind: nostr.KindTextNote, CreatedAt: at, Content: s})
	}
	var gone []string
	for i := range 30 {
		ev := note(now-9*day-nostr.Timestamp(i), "past the window")
		saveEv(t, feedDB, ev)
		gone = append(gone, ev.ID)
	}
	kept := note(now-7*day, "inside the window")
	saveEv(t, feedDB, kept)
	var mine []string
	for _, db := range []DBBackend{outboxDB, inboxDB, chatDB} {
		ev := note(now-60*day, "own note, mention or message")
		saveEv(t, db, ev)
		mine = append(mine, ev.ID)
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { runWebFeedPrune(ctx, time.Millisecond, time.Hour); close(done) }()
	deadline := time.Now().Add(10 * time.Second)
	for countIn(t, feedDB, nostr.Filter{IDs: gone}) > 0 {
		if time.Now().After(deadline) {
			cancel()
			t.Fatalf("%d of %d old feed notes still there", countIn(t, feedDB, nostr.Filter{IDs: gone}), len(gone))
		}
		time.Sleep(10 * time.Millisecond)
	}
	cancel()
	<-done

	if countIn(t, feedDB, nostr.Filter{IDs: []string{kept.ID}}) != 1 {
		t.Fatal("pruned a feed note inside the window")
	}
	for i, db := range []DBBackend{outboxDB, inboxDB, chatDB} {
		if countIn(t, db, nostr.Filter{IDs: []string{mine[i]}}) != 1 {
			t.Fatalf("pruned an old note outside the feed (store %d)", i)
		}
	}
	if n := pruneFeedCacheNow(context.Background()); n != 0 {
		t.Fatalf("a second pass deleted %d", n)
	}
}
