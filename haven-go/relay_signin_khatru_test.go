package main

import (
	"context"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore/slicestore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// nostrLandRelay is a real khatru relay that behaves like wss://nostr.land and
// wss://aggr.nostr.land as probed on 2026-12-07 (RESEARCH/NV_NIP42_AUTH_REQUIRED_2026_12_07.md):
// AUTH challenge on connect; every REQ before a sign-in gets
// CLOSED "auth-required: …" and every EVENT gets OK false "auth-required: …".
// The 22242's signature, challenge and relay tag are checked by khatru itself.
type nostrLandRelay struct {
	url      string
	relay    *khatru.Relay
	refusedE atomic.Int32 // EVENTs refused before a sign-in
	refusedR atomic.Int32 // REQs refused before a sign-in
	authedAs atomic.Pointer[string]
}

func newNostrLandRelay(t *testing.T) *nostrLandRelay {
	t.Helper()
	n := &nostrLandRelay{relay: khatru.NewRelay()}
	db := &slicestore.SliceStore{}
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	r := n.relay
	r.StoreEvent = append(r.StoreEvent, db.SaveEvent)
	r.QueryEvents = append(r.QueryEvents, db.QueryEvents)
	r.OnConnect = append(r.OnConnect, func(ctx context.Context) { khatru.RequestAuth(ctx) })
	r.RejectFilter = append(r.RejectFilter, func(ctx context.Context, _ nostr.Filter) (bool, string) {
		if pk := khatru.GetAuthed(ctx); pk != "" {
			n.authedAs.Store(&pk)
			return false, ""
		}
		n.refusedR.Add(1)
		return true, "auth-required: auth required for aggregator"
	})
	r.RejectEvent = append(r.RejectEvent, func(ctx context.Context, _ *nostr.Event) (bool, string) {
		if pk := khatru.GetAuthed(ctx); pk != "" {
			n.authedAs.Store(&pk)
			return false, ""
		}
		n.refusedE.Add(1)
		return true, "auth-required: trying to publish"
	})
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	n.url = nostr.NormalizeURL("ws" + strings.TrimPrefix(srv.URL, "http"))
	r.ServiceURL = n.url
	return n
}

// publishAuthed posts ev as a third party that signs in with its own
// throwaway key, the way another client would put a DM on the relay.
func (n *nostrLandRelay) publishAuthed(t *testing.T, ev nostr.Event) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	other := nostr.GeneratePrivateKey()
	rl, err := nostr.RelayConnect(ctx, n.url, nostr.WithAutoAuth{
		Sign: func(_ context.Context, _ string, ae *nostr.Event) error { return ae.Sign(other) },
	})
	if err != nil {
		t.Fatal(err)
	}
	defer rl.Close()
	if err := rl.Publish(ctx, ev); err != nil {
		t.Fatalf("third-party publish: %v", err)
	}
}

func signedDM(t *testing.T, to string) nostr.Event {
	t.Helper()
	ev := nostr.Event{Kind: 4, CreatedAt: nostr.Now(), Content: "ciphertext", Tags: nostr.Tags{{"p", to}}}
	if err := ev.Sign(nostr.GeneratePrivateKey()); err != nil {
		t.Fatal(err)
	}
	return ev
}

// The blastr copy of a post to the owner's own nostr.land-style relay is
// accepted after one sign-in (was: 3 unauthenticated tries, all refused).
func TestNostrLandBlastrCopyLands(t *testing.T) {
	n := newNostrLandRelay(t)
	sk := signInSetup(t, n.url)
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	ev := signInNote(t, sk)
	if got := publishWithRetry(context.Background(), n.url, ev, 5*time.Second, 2); got != publishAccepted {
		t.Fatalf("publishWithRetry = %d, want publishAccepted (%d); refused EVENTs %d", got, publishAccepted, n.refusedE.Load())
	}
	if p := n.authedAs.Load(); p == nil || *p != config.OwnerPubKey {
		t.Fatalf("relay saw no sign-in by the owner")
	}
	if n.refusedE.Load() != 1 {
		t.Fatalf("refused EVENTs = %d, want 1 (the first, before the sign-in)", n.refusedE.Load())
	}
}

// Engine reads (import, catch-up: pool.FetchMany) get the owner's DMs from an
// aggregator that refuses every read until a sign-in (was: CLOSED, 0 events).
func TestNostrLandEngineReadSignsIn(t *testing.T) {
	n := newNostrLandRelay(t)
	sk := signInSetup(t, n.url)
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	n.publishAuthed(t, signedDM(t, config.OwnerPubKey))
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	got := 0
	for range pool.FetchMany(ctx, []string{n.url}, nostr.Filter{Kinds: []int{4}, Tags: nostr.TagMap{"p": {config.OwnerPubKey}}}) {
		got++
	}
	if got != 1 {
		t.Fatalf("FetchMany got %d events, want 1; refused REQs %d", got, n.refusedR.Load())
	}
}

// The live inbox (pool.SubscribeMany, as subscribeInboxAndChat reads) stays
// open after the sign-in and receives a DM posted afterwards (was: CLOSED at
// once, so DMs on nostr.land never arrived through the engine).
func TestNostrLandLiveInboxReceives(t *testing.T) {
	n := newNostrLandRelay(t)
	sk := signInSetup(t, n.url)
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	now := nostr.Now()
	ch := pool.SubscribeMany(ctx, []string{n.url}, nostr.Filter{Kinds: []int{4}, Tags: nostr.TagMap{"p": {config.OwnerPubKey}}, Since: &now})
	// Wait until the relay has served the (resent) REQ, then post.
	deadline := time.Now().Add(5 * time.Second)
	for n.authedAs.Load() == nil && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	time.Sleep(100 * time.Millisecond)
	dm := signedDM(t, config.OwnerPubKey)
	n.publishAuthed(t, dm)
	select {
	case ev, ok := <-ch:
		if !ok {
			t.Fatalf("live subscription closed; refused REQs %d", n.refusedR.Load())
		}
		if ev.ID != dm.ID {
			t.Fatalf("got %s, want the live DM %s", ev.ID, dm.ID)
		}
	case <-ctx.Done():
		t.Fatalf("no live DM; refused REQs %d", n.refusedR.Load())
	}
}

// Without the owner's key (bunker / read-only), the same relay is never signed
// in to: the post is refused once, counted as failed, not sent three times.
func TestNostrLandNoKeyNeverSigns(t *testing.T) {
	n := newNostrLandRelay(t)
	sk := signInSetup(t, n.url) // no setRelaySignInKey
	ev := signInNote(t, sk)
	if got := publishWithRetry(context.Background(), n.url, ev, 3*time.Second, 2); got != publishFailed {
		t.Fatalf("publishWithRetry = %d, want publishFailed", got)
	}
	if n.authedAs.Load() != nil {
		t.Fatalf("relay saw a sign-in without a key")
	}
	if n.refusedE.Load() != 1 {
		t.Fatalf("refused EVENTs = %d, want 1 (no back-to-back retries)", n.refusedE.Load())
	}
}
