package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/fiatjaf/eventstore/slicestore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// A standalone haven behind its own nginx/Caddy or a Tor onion sees every
// client as loopback; the door's headers must keep the /feed gate shut.
func TestFeedGateHoldsBehindLoopbackFrontDoor(t *testing.T) {
	owner := nostr.GeneratePrivateKey()
	ownerPK, _ := nostr.GetPublicKey(owner)
	withAccounts(t, ownerPK)
	follow := nostr.GeneratePrivateKey()

	doors := map[string]func(r *http.Request){
		"x-forwarded-for": func(r *http.Request) { r.Header.Set("X-Forwarded-For", "203.0.113.9") },
		"x-real-ip":       func(r *http.Request) { r.Header.Set("X-Real-Ip", "203.0.113.9") },
		"forwarded":       func(r *http.Request) { r.Header.Set("Forwarded", "for=203.0.113.9") },
		"onion host":      func(r *http.Request) { r.Host = "abcdefghijklmnop.onion" },
		"domain host":     func(r *http.Request) { r.Host = "relay.example.com" },
		"cloudflare":      func(r *http.Request) { r.Header.Set("Cf-Connecting-Ip", "203.0.113.9") },
		"via":             func(r *http.Request) { r.Header.Set("Via", "1.1 caddy") },
		"browser origin":  func(r *http.Request) { r.Header.Set("Origin", "https://evil.example") },
	}
	for name, door := range doors {
		t.Run(name, func(t *testing.T) {
			rl := khatru.NewRelay()
			wireFeedReadPolicy(rl)
			db := &slicestore.SliceStore{}
			if err := db.Init(); err != nil {
				t.Fatal(err)
			}
			rl.StoreEvent = append(rl.StoreEvent, db.SaveEvent)
			rl.QueryEvents = append(rl.QueryEvents, db.QueryEvents)
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				door(r)
				rl.ServeHTTP(w, r)
			}))
			t.Cleanup(srv.Close)
			url := nostr.NormalizeURL("ws" + strings.TrimPrefix(srv.URL, "http"))
			rl.ServiceURL = url
			gateSeed(t, url, gateEvent(follow, 1, nil))
			got, reason := readResult(t, url, nostr.Filter{Kinds: []int{1}}, "")
			if len(got) != 0 || !strings.HasPrefix(reason, "auth-required:") {
				t.Fatalf("read through %s: %d events, closed %q; want refused", name, len(got), reason)
			}
		})
	}
}

func TestForwardedRequestKeepsAppLoopback(t *testing.T) {
	for _, host := range []string{"127.0.0.1:4869", "localhost:4869", "[::1]:4869", "localhost"} {
		r := httptest.NewRequest("GET", "/feed", nil)
		r.RemoteAddr = "127.0.0.1:5000"
		r.Host = host
		if forwardedRequest(r) {
			t.Errorf("app dial to %s counted as forwarded", host)
		}
	}
	r := httptest.NewRequest("GET", "/feed", nil)
	r.RemoteAddr = "127.0.0.1:5000"
	r.Host = "127.0.0.1:4869"
	r.Header.Set("Origin", "http://localhost:5173")
	if forwardedRequest(r) {
		t.Error("loopback Origin counted as forwarded")
	}
}
