package main

import (
	"context"
	"log"
	"slices"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
)

// subscribeLiveGiftWraps keeps a live kind-1059 subscription floored at the
// gift-wrap backdate window, re-opened on every disconnect. Wraps that arrive
// before EOSE (or before liveWrapSettle) are stored backlog and go through the
// normal age gate, so startup and reconnects stay quiet; wraps that arrive
// after it were just published and notify even with a backdated created_at.
// Duplicates are skipped in processInboxEvent, so the overlap with the main
// subscription and with each reconnect's re-sent window costs nothing.
func subscribeLiveGiftWraps(ctx context.Context, relays, pTags []string, wdbInbox, wdbChat eventstore.RelayWrapper, rejects *tempRejects) {
	var backoff time.Duration
	for ctx.Err() == nil {
		since := nostr.Timestamp(time.Now().Add(-giftWrapBackdateSlack).Unix())
		filter := nostr.Filter{
			Kinds: []int{nostr.KindGiftWrap},
			Tags:  nostr.TagMap{"p": pTags},
			Since: &since,
		}
		eose := make(chan struct{})
		settled := time.After(liveWrapSettle)
		live := false
		opened := time.Now()
		for ev := range pool.SubscribeManyNotifyEOSE(ctx, slices.Clone(relays), filter, eose) {
			if !live {
				select {
				case <-eose:
					live = true
				case <-settled:
					live = true
				default:
				}
			}
			processInboxEvent(ctx, ev, wdbInbox, wdbChat, nil, rejects, live)
		}
		if ctx.Err() != nil {
			return
		}
		// Every reopen re-sends the two-day window, so a relay that replays
		// it and drops the socket must back off like the inbox one does:
		// resetting on "saw an event" kept this at one second forever.
		var wait time.Duration
		wait, backoff = nextResubscribeBackoff(backoff, time.Since(opened))
		log.Println("📢 gift-wrap subscription closed, reconnecting in", wait)
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
	}
}
