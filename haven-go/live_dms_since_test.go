package main

import (
	"context"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
)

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
			relay := newFakeMac(t, false, 0, func(_ context.Context, fl nostr.Filter) (bool, string) { asked <- fl; return false, "" })
			ctx, cancel := context.WithCancel(f.ctx)
			defer cancel()
			pool = nostr.NewSimplePool(ctx)
			done := make(chan struct{})
			go func() {
				defer close(done)
				subscribeLiveGiftWraps(ctx, &liveInboxRelays{relays: []string{relay.url}, changed: make(chan struct{})}, []string{f.a}, nostr.Now()-tc.off,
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
