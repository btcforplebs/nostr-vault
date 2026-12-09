package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/nbd-wtf/go-nostr"
)

// A sign-in that failed for want of a key is tried again on the same open
// socket once the key changes (RetryAutoAuthFailures), not only after a
// reconnect; without a key change the failure still stands.
func TestAutoAuthRetriesFailureAfterKeyChange(t *testing.T) {
	n := newNostrLandRelay(t)
	var key atomic.Pointer[string]
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	rl, err := nostr.RelayConnect(ctx, n.url, nostr.WithAutoAuth{
		Sign: func(_ context.Context, _ string, ev *nostr.Event) error {
			p := key.Load()
			if p == nil {
				return errSignInNoKey
			}
			return ev.Sign(*p)
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer rl.Close()
	sk := nostr.GeneratePrivateKey()
	note := func() nostr.Event {
		ev := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "hi"}
		_ = ev.Sign(sk)
		return ev
	}
	if err := rl.Publish(ctx, note()); err == nil {
		t.Fatal("publish with no key: want refused")
	}
	if err := rl.Publish(ctx, note()); err == nil {
		t.Fatal("same key state: the cached failure should stand")
	}
	key.Store(&sk)
	nostr.RetryAutoAuthFailures()
	if err := rl.Publish(ctx, note()); err != nil {
		t.Fatalf("after the key arrived, same socket: %v", err)
	}
	if n.authedAs.Load() == nil {
		t.Fatal("relay never saw the sign-in")
	}
}

// A relay that drops the socket after the AUTH, before any OK, must not be
// reported as signed in.
func TestAutoAuthDropBeforeOKIsAFailure(t *testing.T) {
	up := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer c.Close()
		_ = c.WriteJSON([]any{"AUTH", "challenge"})
		for {
			_, msg, err := c.ReadMessage()
			if err != nil {
				return
			}
			var env []json.RawMessage
			if json.Unmarshal(msg, &env) != nil || len(env) < 2 {
				continue
			}
			var typ string
			_ = json.Unmarshal(env[0], &typ)
			switch typ {
			case "EVENT":
				var ev nostr.Event
				_ = json.Unmarshal(env[1], &ev)
				_ = c.WriteJSON([]any{"OK", ev.ID, false, "auth-required: sign in"})
			case "AUTH":
				return // drop with no OK
			}
		}
	}))
	defer srv.Close()
	url := "ws" + strings.TrimPrefix(srv.URL, "http")
	sk := nostr.GeneratePrivateKey()
	for i := 0; i < 20; i++ {
		var done atomic.Pointer[error]
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		rl, err := nostr.RelayConnect(ctx, url, nostr.WithAutoAuth{
			Sign: func(_ context.Context, _ string, ev *nostr.Event) error { return ev.Sign(sk) },
			Done: func(_ string, err error) { done.Store(&err) },
		})
		if err != nil {
			cancel()
			t.Fatal(err)
		}
		ev := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "x"}
		_ = ev.Sign(sk)
		perr := rl.Publish(ctx, ev)
		cancel()
		rl.Close()
		if perr == nil {
			t.Fatalf("run %d: publish reported success after a dropped socket", i)
		}
		if p := done.Load(); p == nil || *p == nil {
			t.Fatalf("run %d: sign-in reported as done OK after the socket dropped before OK", i)
		}
	}
}
