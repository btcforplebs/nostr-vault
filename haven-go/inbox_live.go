package main

import (
	"context"
	"log"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/pkg/runsafe"
)

// subscribeLiveGiftWraps keeps a live kind-1059 subscription floored at the
// gift-wrap backdate window, re-opened on every disconnect. Wraps that arrive
// before EOSE (or before liveWrapSettle) are stored backlog and go through the
// normal age gate, so startup and reconnects stay quiet; wraps that arrive
// after it were just published and notify even with a backdated created_at.
// Duplicates are skipped in processInboxEvent, so the overlap with the main
// subscription and with each reconnect's re-sent window costs nothing.
func subscribeLiveGiftWraps(ctx context.Context, inbox *liveInboxRelays, pTags []string, wdbInbox, wdbChat eventstore.RelayWrapper, rejects *tempRejects) {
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
		relays, sub, end := inbox.session(ctx)
		for ev := range pool.SubscribeManyNotifyEOSE(sub, slices.Clone(relays), filter, eose) {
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
		moved := end()
		if ctx.Err() != nil {
			return
		}
		if moved {
			backoff = 0
			continue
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

// liveInboxRelays is the relay set the inbox subscriptions and catch-up use:
// the start's, then again after every relay-list reload that changes it
// (relayListsChanged), so a Settings > Relays Save reaches a running relay.
type liveInboxRelays struct {
	mu      sync.Mutex
	relays  []string
	changed chan struct{}
}

// reload is relayListsChanged() taken before initial was built, so a reload
// made while the start fetched the account's inbox relays is not missed.
func watchInboxRelays(ctx context.Context, reload <-chan struct{}, initial []string) *liveInboxRelays {
	l := &liveInboxRelays{relays: initial, changed: make(chan struct{})}
	runsafe.Go("inbox.relays", func() {
		for {
			select {
			case <-ctx.Done():
				return
			case <-reload:
			}
			// Taken before the work below, so a reload made meanwhile is not missed.
			reload = relayListsChanged()
			next := withAccountInboxRelays(ctx, inboxRelays())
			if ctx.Err() != nil {
				return
			}
			l.set(next)
		}
	})
	return l
}

// set takes next when it is a different set of relays, and ends the open sessions.
func (l *liveInboxRelays) set(next []string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if sameRelaySet(l.relays, next) {
		return
	}
	l.relays = next
	close(l.changed)
	l.changed = make(chan struct{})
	log.Println("📢 inbox relays changed, resubscribing on", len(next), "relays")
}

func (l *liveInboxRelays) get() []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.relays
}

// session is one subscription's relays and context: the context ends with
// ctx, or when the relays change. end releases it and says whether they did,
// so the caller resubscribes at once instead of backing off.
func (l *liveInboxRelays) session(ctx context.Context) (relays []string, sub context.Context, end func() (moved bool)) {
	l.mu.Lock()
	relays, changed := l.relays, l.changed
	l.mu.Unlock()
	sub, cancel := context.WithCancel(ctx)
	var moved atomic.Bool
	go func() {
		select {
		case <-changed:
			moved.Store(true)
			cancel()
		case <-sub.Done():
		}
	}()
	return relays, sub, func() bool {
		cancel()
		return moved.Load()
	}
}

func sameRelaySet(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	as, bs := slices.Clone(a), slices.Clone(b)
	slices.Sort(as)
	slices.Sort(bs)
	return slices.Equal(as, bs)
}
