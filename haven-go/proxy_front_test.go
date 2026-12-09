//go:build !(js && wasm)

package main

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/barrydeen/haven/internal/box"
	"github.com/fiatjaf/eventstore/slicestore"
	"github.com/fiatjaf/khatru"
	"github.com/fiatjaf/khatru/policies"
	"github.com/nbd-wtf/go-nostr"
)

// The whole path as on the box: a LAN client → havend's front proxy
// (box.EngineProxy, which sets X-Forwarded-For) → the engine's root handler →
// a khatru relay with the private relay's connection limiter. The client is
// placed on the LAN by its peer address at havend's socket.
func TestBoxFrontDoorRateLimitsTheRealClient(t *testing.T) {
	skipWithoutSockets(t)
	prev := behindProxy
	behindProxy = true
	t.Cleanup(func() { behindProxy = prev })

	relay := khatru.NewRelay()
	relay.RejectConnection = append(relay.RejectConnection,
		bypassLocalhostConnectionLimiter(policies.ConnectionRateLimiter(3, 5*time.Minute, 9)))
	engine := httptest.NewServer(proxyAware(relay.ServeHTTP))
	t.Cleanup(engine.Close)
	enginePort := engine.Listener.Addr().(*net.TCPAddr).Port

	front := box.EngineProxy(enginePort)
	peer := "192.168.1.50:51000"
	door := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.RemoteAddr = peer
		front.ServeHTTP(w, r)
	}))
	t.Cleanup(door.Close)
	url := "ws" + strings.TrimPrefix(door.URL, "http")

	dial := func(n int) int {
		ok := 0
		for i := 0; i < n; i++ {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			r, err := nostr.RelayConnect(ctx, url)
			cancel()
			if err == nil {
				ok++
				r.Close()
			}
		}
		return ok
	}
	if got := dial(30); got != 9 {
		t.Fatalf("LAN client through havend: %d/30 connections, want the burst of 9", got)
	}
	// A client spoofing X-Forwarded-For at havend gets nothing for it: havend
	// replaces the header, so the engine still sees the same LAN peer.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if _, err := nostr.RelayConnect(ctx, url, nostr.WithRequestHeader{"X-Forwarded-For": []string{"127.0.0.1"}}); err == nil {
		t.Fatal("spoofed X-Forwarded-For got the loopback pass")
	}
	// The box's own loopback client stays unlimited.
	peer = "127.0.0.1:52000"
	if got := dial(15); got != 15 {
		t.Fatalf("loopback through havend: %d/15", got)
	}
}

// On the box the front door hands every websocket upgrade to the engine with
// no route or auth check of its own, so /feed must still ask a LAN client to
// sign in. havend's own calls (loopback, no X-Forwarded-For) read as before.
func TestBoxFrontDoorFeedNeedsSignIn(t *testing.T) {
	skipWithoutSockets(t)
	prev := behindProxy
	behindProxy = true
	t.Cleanup(func() { behindProxy = prev })

	owner := nostr.GeneratePrivateKey()
	ownerPK, _ := nostr.GetPublicKey(owner)
	withAccounts(t, ownerPK)

	rl := khatru.NewRelay()
	wireFeedReadPolicy(rl)
	db := &slicestore.SliceStore{}
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	rl.StoreEvent = append(rl.StoreEvent, db.SaveEvent)
	rl.QueryEvents = append(rl.QueryEvents, db.QueryEvents)
	engine := httptest.NewServer(proxyAware(rl.ServeHTTP))
	t.Cleanup(engine.Close)
	engineURL := nostr.NormalizeURL("ws" + strings.TrimPrefix(engine.URL, "http"))

	front := box.EngineProxy(engine.Listener.Addr().(*net.TCPAddr).Port)
	peer := "192.168.1.50:51000"
	door := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.RemoteAddr = peer
		front.ServeHTTP(w, r)
	}))
	t.Cleanup(door.Close)
	doorURL := nostr.NormalizeURL("ws" + strings.TrimPrefix(door.URL, "http"))

	gateSeed(t, engineURL, gateEvent(nostr.GeneratePrivateKey(), 1, nil))

	if got, reason := readResult(t, engineURL, nostr.Filter{Kinds: []int{1}}, ""); reason != "" || len(got) != 1 {
		t.Fatalf("havend's own read: %d events, closed %q", len(got), reason)
	}
	// AUTH is checked against the relay URL the client dialled.
	rl.ServiceURL = doorURL
	if got, reason := readResult(t, doorURL, nostr.Filter{Kinds: []int{1}}, ""); len(got) != 0 || !strings.HasPrefix(reason, "auth-required:") {
		t.Fatalf("LAN read through the box door without sign-in: %d events, closed %q; want refused", len(got), reason)
	}
	if got, reason := readResult(t, doorURL, nostr.Filter{Kinds: []int{1}}, owner); reason != "" || len(got) != 1 {
		t.Fatalf("LAN read through the box door signed in as the owner: %d events, closed %q", len(got), reason)
	}

	// The box's own window (the Linux desktop app, a browser on the box)
	// loads the web app from havend on loopback and reads /feed through the
	// same door, which adds X-Forwarded-Host/Proto. It reads without signing
	// in, as on master.
	peer = "127.0.0.1:52000"
	if got, reason := readResult(t, doorURL, nostr.Filter{Kinds: []int{1}}, ""); reason != "" || len(got) != 1 {
		t.Fatalf("box's own loopback read through havend: %d events, closed %q", len(got), reason)
	}
	// ...with its own loopback Origin too.
	if got, reason := readResultWithHeader(t, doorURL, nostr.Filter{Kinds: []int{1}}, http.Header{"Origin": {"http://127.0.0.1:8080"}}); reason != "" || len(got) != 1 {
		t.Fatalf("box's own window (Origin 127.0.0.1:8080) through havend: %d events, closed %q", len(got), reason)
	}
	// A rebinding page on the box's loopback still doesn't get through.
	if got, reason := readResultWithHeader(t, doorURL, nostr.Filter{Kinds: []int{1}}, http.Header{"Origin": {"http://evil.example"}}); len(got) != 0 || !strings.HasPrefix(reason, "auth-required:") {
		t.Fatalf("foreign Origin on loopback through havend: %d events, closed %q; want refused", len(got), reason)
	}
}
