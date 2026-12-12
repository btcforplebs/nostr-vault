package main

// The browser build's feed-cache prune. Natively syncFeed prunes /feed after
// every round (feedsync.go). The browser build runs no syncFeed: the web
// app's feed sync is JavaScript (web-vault net/sync.js) writing into /feed, so
// nothing aged that cache out and it grew without end. runWebFeedPrune gives
// it the same rule: /feed notes older than FEED_SYNC_WINDOW_DAYS + 1 days
// (8 by default) are deleted. Only feedDB is touched; your own notes
// (outbox), mentions (inbox) and messages (chat, private) stay until you
// delete them.

import (
	"context"
	"time"

	"github.com/fiatjaf/eventstore"
)

const (
	// webFeedPruneFirst lets the page's first feed sync go first.
	webFeedPruneFirst = 2 * time.Minute
	webFeedPruneEvery = time.Hour
	// webFeedPruneRounds bounds one pass: pruneFeed deletes at most 10,000
	// notes a call, so this clears a 200,000-note backlog in one pass.
	webFeedPruneRounds = 20
)

// pruneFeedCacheNow deletes /feed notes past the feed window until a round
// deletes none, then compacts. Returns how many it deleted.
func pruneFeedCacheNow(ctx context.Context) int {
	if feedDB == nil {
		return 0
	}
	wdb := eventstore.RelayWrapper{Store: feedDB}
	total := 0
	for range webFeedPruneRounds {
		n := pruneFeed(ctx, wdb)
		total += n
		if n == 0 || ctx.Err() != nil {
			break
		}
	}
	compactAfterPrune(feedDB, total, time.Now())
	return total
}

// runWebFeedPrune prunes the feed cache after first, then every every, until
// ctx ends.
func runWebFeedPrune(ctx context.Context, first, every time.Duration) {
	t := time.NewTimer(first)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
		pruneFeedCacheNow(ctx)
		t.Reset(every)
	}
}
