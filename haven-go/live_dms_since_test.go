package main

import (
	"context"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// newAskedRelay is an empty relay that hands each filter to ask. It has no
// store: a test that ends on the ask would close it under the relay's query.
func newAskedRelay(t *testing.T, ask func(context.Context, nostr.Filter) (bool, string)) string {
	t.Helper()
	rl := khatru.NewRelay()
	rl.RejectFilter = append(rl.RejectFilter, ask)
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	return "ws" + strings.TrimPrefix(srv.URL, "http")
}

// The live DM subscription asks from where the vault left off when that is
// further back than its window, and never for less than the window.
func TestLiveDMsStartWhereTheVaultLeftOff(t *testing.T) {
	skipWithoutSockets(t)
	f := newDMFixture(t)
	prev := pool
	t.Cleanup(func() { pool = prev })
	window := nostr.Timestamp(liveDMWindow / time.Second)
	for _, tc := range []struct {
		name      string
		off, want nostr.Timestamp
	}{{"off for six days", 6 * day, 6 * day}, {"off for an hour", 3600, window}} {
		t.Run(tc.name, func(t *testing.T) {
			asked := make(chan nostr.Filter, 8)
			relay := newAskedRelay(t, func(_ context.Context, fl nostr.Filter) (bool, string) { asked <- fl; return false, "" })
			ctx, cancel := context.WithCancel(f.ctx)
			defer cancel()
			pool = nostr.NewSimplePool(ctx)
			done := make(chan struct{})
			go func() {
				defer close(done)
				subscribeLiveGiftWraps(ctx, &liveInboxRelays{relays: []string{relay}, changed: make(chan struct{})}, []string{f.a}, nostr.Now()-tc.off,
					eventstore.RelayWrapper{Store: inboxDB}, eventstore.RelayWrapper{Store: chatDB}, &tempRejects{})
			}()
			select {
			case fl := <-asked:
				if got := nostr.Now() - *fl.Since; got < tc.want-5 || got > tc.want+5 {
					t.Errorf("asked %d s back, want %d", got, tc.want)
				}
			case <-time.After(10 * time.Second):
				t.Error("no REQ")
			}
			cancel()
			<-done
		})
	}
}

// A session that ended before its relays answered leaves the start where it
// was: the next one still asks from where the vault left off.
func TestLiveDMsKeepTheStartUntilAnswered(t *testing.T) {
	skipWithoutSockets(t)
	f := newDMFixture(t)
	prev := pool
	t.Cleanup(func() { pool = prev })
	const off = 6 * day

	// run checks that the ask that arrives on asked goes back the whole time off.
	run := func(t *testing.T, inbox *liveInboxRelays, asked <-chan nostr.Filter, during func()) {
		t.Helper()
		ctx, cancel := context.WithCancel(f.ctx)
		pool = nostr.NewSimplePool(ctx)
		done := make(chan struct{})
		go func() {
			defer close(done)
			subscribeLiveGiftWraps(ctx, inbox, []string{f.a}, nostr.Now()-off,
				eventstore.RelayWrapper{Store: inboxDB}, eventstore.RelayWrapper{Store: chatDB}, &tempRejects{})
		}()
		defer func() { cancel(); <-done }()
		during()
		select {
		case fl := <-asked:
			if got := nostr.Now() - *fl.Since; got < off-5 || got > off+20 {
				t.Errorf("second ask went %d s back, want %d", got, off)
			}
		case <-time.After(20 * time.Second):
			t.Error("no second REQ")
		}
	}

	t.Run("the relays change first", func(t *testing.T) {
		for range 10 {
			first, asked := make(chan struct{}, 8), make(chan nostr.Filter, 8)
			slow := newAskedRelay(t, func(context.Context, nostr.Filter) (bool, string) {
				first <- struct{}{}
				time.Sleep(200 * time.Millisecond)
				return false, ""
			})
			next := newAskedRelay(t, func(_ context.Context, fl nostr.Filter) (bool, string) { asked <- fl; return false, "" })
			inbox := &liveInboxRelays{relays: []string{slow}, changed: make(chan struct{})}
			run(t, inbox, asked, func() { <-first; inbox.set([]string{next}) })
		}
	})
	t.Run("the relay closes the first ask", func(t *testing.T) {
		var asks atomic.Int32
		asked := make(chan nostr.Filter, 8)
		relay := newAskedRelay(t, func(_ context.Context, fl nostr.Filter) (bool, string) {
			if asks.Add(1) == 1 {
				return true, "rate-limited: slow down"
			}
			asked <- fl
			return false, ""
		})
		run(t, &liveInboxRelays{relays: []string{relay}, changed: make(chan struct{})}, asked, func() {})
	})
}

func TestAnsweredFor(t *testing.T) {
	sub, cancel := context.WithCancel(context.Background())
	eose := make(chan struct{})
	answered := answeredFor(sub, eose)
	if got := answered(); got != 0 {
		t.Errorf("before the answer: %v, want 0", got)
	}
	close(eose)
	time.Sleep(100 * time.Millisecond)
	if answered() == 0 {
		t.Error("answered, but not counted")
	}
	cancel()
	if answered() == 0 {
		t.Error("the answer was forgotten when the session ended")
	}

	sub, cancel = context.WithCancel(context.Background())
	eose = make(chan struct{})
	answered = answeredFor(sub, eose)
	cancel()
	close(eose)
	time.Sleep(100 * time.Millisecond)
	if got := answered(); got != 0 {
		t.Errorf("cancelled before the answer: %v, want 0", got)
	}
}
