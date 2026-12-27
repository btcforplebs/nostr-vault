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

// liveDMWindow is how far back the live DM subscription asks: the whole
// backdate window of a wrap, and six hours for one that reaches a relay late
// or goes into a connection nobody has noticed is dead.
const liveDMWindow = giftWrapBackdateSlack + 6*time.Hour

// subscribeLiveGiftWraps keeps the live DM subscription (kind 4 and kind-1059
// gift wraps, liveDMFilters) floored at liveDMWindow: when it opens, when it
// is re-opened, and when the pool brings a dropped relay back
// (WithResumeWindow). A wrap's date says little about when it was sent, and a
// kind 4 can go into a connection that died unnoticed or reach the relay hours
// late; asking only from the drop on lost all of those for good.
//
// from is where the vault's last run left off: after a longer time off the
// first session asks from there, and so does every one after it until one has
// had its answers and stayed up (answeredFor).
//
// Wraps that arrive before EOSE (or before liveWrapSettle) are stored backlog
// and go through the normal age gate, so startup and reconnects stay quiet;
// wraps that arrive after it were just published and notify even with a
// backdated created_at. Duplicates are skipped in processInboxEvent, so each
// reconnect's re-sent window costs only its download.
func subscribeLiveGiftWraps(ctx context.Context, inbox *liveInboxRelays, pTags []string, from nostr.Timestamp, wdbInbox, wdbChat eventstore.RelayWrapper, rejects *tempRejects) {
	var backoff time.Duration
	strangers := &strangerDMs{}
	for ctx.Err() == nil {
		since := min(from, nostr.Timestamp(time.Now().Add(-liveDMWindow).Unix()))
		eose := make(chan struct{})
		settled := time.After(liveWrapSettle)
		live := false
		opened := time.Now()
		relays, sub, end := inbox.session(ctx)
		answered := answeredFor(sub, eose)
		for ev := range pool.SubManyNotifyEOSE(sub, slices.Clone(relays), liveDMFilters(pTags, since), eose, nostr.WithResumeWindow(liveDMWindow)) {
			if !live {
				select {
				case <-eose:
					live = true
				case <-settled:
					live = true
				default:
				}
			}
			strangers.take(ctx, ev, func(ev nostr.RelayEvent) {
				processInboxEvent(ctx, ev, wdbInbox, wdbChat, nil, rejects, live)
			})
		}
		if answered() >= healthySubscription {
			from = nostr.Now()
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
		log.Println("📢 DM subscription closed, reconnecting in", wait)
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
	}
}

// answeredFor returns how long ago every relay of the session sub had answered,
// zero when they had not. The pool closes eose for a relay that gives up too:
// when sub is cancelled, which is told apart here, and when the relay closes
// the ask. If they all do that the session ends at once, so the caller also
// wants it to have stayed up for a while.
func answeredFor(sub context.Context, eose <-chan struct{}) func() time.Duration {
	var at atomic.Pointer[time.Time]
	go func() {
		select {
		case <-sub.Done():
		case <-eose:
			if now := time.Now(); sub.Err() == nil {
				at.Store(&now)
			}
		}
	}()
	return func() time.Duration {
		if t := at.Load(); t != nil {
			return time.Since(*t)
		}
		return 0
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
	late := neverConnect.answeredLate()
	runsafe.Go("inbox.relays", func() {
		for {
			select {
			case <-ctx.Done():
				return
			case <-late:
				// Relays closed their part of a session, for good, when the
				// sign-in was refused (never_connect_lookup.go).
				late = neverConnect.answeredLate()
				l.reopen()
				continue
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
	l.reopenLocked()
	log.Println("📢 inbox relays changed, resubscribing on", len(next), "relays")
}

// reopen ends the open sessions; each starts again on the same relays.
func (l *liveInboxRelays) reopen() {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.reopenLocked()
}

func (l *liveInboxRelays) reopenLocked() {
	close(l.changed)
	l.changed = make(chan struct{})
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
