package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/fiatjaf/eventstore/slicestore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// Tests for the hardening in the khatru copy (third_party/khatru/HAVEN_FORK.md).

// countingBody counts how many bytes the handler read.
type countingBody struct {
	r io.Reader
	n atomic.Int64
}

func (c *countingBody) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.n.Add(int64(n))
	return n, err
}
func (c *countingBody) Close() error { return nil }

func nip86Request(body *countingBody, auth string) *http.Request {
	req := httptest.NewRequest("POST", "http://relay.test/", nil)
	req.Body = body
	req.Header.Set("Content-Type", "application/nostr+json+rpc")
	if auth != "" {
		req.Header.Set("Authorization", auth)
	}
	return req
}

func TestNIP86NoAuthReadsNoBody(t *testing.T) {
	rl := khatru.NewRelay()
	body := &countingBody{r: bytes.NewReader(make([]byte, 4<<20))}
	w := httptest.NewRecorder()
	rl.HandleNIP86(w, nip86Request(body, ""))
	if got := body.n.Load(); got != 0 {
		t.Fatalf("read %d body bytes before checking auth, want 0", got)
	}
	if !strings.Contains(w.Body.String(), "missing auth") {
		t.Fatalf("response %q, want missing auth", w.Body.String())
	}
}

func TestNIP86BodyCapped(t *testing.T) {
	rl := khatru.NewRelay()
	body := &countingBody{r: bytes.NewReader(make([]byte, 4<<20))}
	sk := nostr.GeneratePrivateKey()
	ev := nostr.Event{Kind: 27235, CreatedAt: nostr.Now(), Tags: nostr.Tags{{"u", "http://relay.test/"}}}
	_ = ev.Sign(sk)
	j, _ := json.Marshal(ev)
	w := httptest.NewRecorder()
	rl.HandleNIP86(w, nip86Request(body, "Nostr "+base64.StdEncoding.EncodeToString(j)))
	if got := body.n.Load(); got > 128<<10 {
		t.Fatalf("read %d body bytes, want the read capped near 64 KiB", got)
	}
}

func TestNIP86MissingUTagNoPanic(t *testing.T) {
	rl := khatru.NewRelay()
	sk := nostr.GeneratePrivateKey()
	ev := nostr.Event{Kind: 27235, CreatedAt: nostr.Now()}
	_ = ev.Sign(sk)
	j, _ := json.Marshal(ev)
	w := httptest.NewRecorder()
	rl.HandleNIP86(w, nip86Request(&countingBody{r: strings.NewReader("{}")}, "Nostr "+base64.StdEncoding.EncodeToString(j)))
	if !strings.Contains(w.Body.String(), "'u' tag") {
		t.Fatalf("response %q, want a 'u' tag error", w.Body.String())
	}
}

func TestGetIPFromRequestIgnoresXFFFromLAN(t *testing.T) {
	r := httptest.NewRequest("GET", "/", nil)
	r.Header.Set("X-Forwarded-For", "8.8.8.8")
	r.RemoteAddr = "192.168.1.50:5555"
	if got := khatru.GetIPFromRequest(r); got != "192.168.1.50" {
		t.Fatalf("LAN peer with X-Forwarded-For: got %q, want its own address", got)
	}
	r.RemoteAddr = "127.0.0.1:5555"
	if got := khatru.GetIPFromRequest(r); got != "8.8.8.8" {
		t.Fatalf("loopback proxy: got %q, want the forwarded client", got)
	}
}

func newHardeningRelay(t *testing.T, tweak func(*khatru.Relay)) (*khatru.Relay, string) {
	t.Helper()
	rl := khatru.NewRelay()
	db := &slicestore.SliceStore{}
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	rl.StoreEvent = append(rl.StoreEvent, db.SaveEvent)
	rl.QueryEvents = append(rl.QueryEvents, db.QueryEvents)
	if tweak != nil {
		tweak(rl)
	}
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	return rl, "ws" + strings.TrimPrefix(srv.URL, "http")
}

// A subscriber that never reads must not hold up the publisher's OK.
func TestStalledReaderDoesNotBlockPublisher(t *testing.T) {
	_, url := newHardeningRelay(t, func(rl *khatru.Relay) {
		rl.WriteWait = 300 * time.Millisecond
		rl.MaxMessageSize = 1 << 20
	})
	d := websocket.Dialer{
		ReadBufferSize: 512,
		NetDial: func(network, addr string) (net.Conn, error) {
			c, err := net.Dial(network, addr)
			if tc, ok := c.(*net.TCPConn); ok {
				_ = tc.SetReadBuffer(4096)
			}
			return c, err
		},
	}
	stalled, _, err := d.Dial(url, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stalled.Close()
	if err := stalled.WriteJSON([]any{"REQ", "s", map[string]any{"kinds": []int{1}, "limit": 0}}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(100 * time.Millisecond)

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	pub, err := nostr.RelayConnect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer pub.Close()
	sk := nostr.GeneratePrivateKey()
	big := strings.Repeat("x", 200<<10)
	start := time.Now()
	for i := 0; i < 60; i++ {
		ev := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: big, Tags: nostr.Tags{{"i", string(rune('a' + i%26))}}}
		_ = ev.Sign(sk)
		pctx, pcancel := context.WithTimeout(ctx, 5*time.Second)
		err := pub.Publish(pctx, ev)
		pcancel()
		if err != nil {
			t.Fatalf("publish %d after %v: %v (stalled subscriber held the OK)", i, time.Since(start), err)
		}
	}
}

// Pongs the relay did not ask for must not keep a connection alive.
func TestUnsolicitedPongsDoNotExtendReads(t *testing.T) {
	_, url := newHardeningRelay(t, func(rl *khatru.Relay) {
		rl.PongWait = 400 * time.Millisecond
		rl.PingPeriod = time.Hour
	})
	c, _, err := websocket.DefaultDialer.Dial(url, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	stop := make(chan struct{})
	defer close(stop)
	go func() {
		tk := time.NewTicker(50 * time.Millisecond)
		defer tk.Stop()
		for {
			select {
			case <-stop:
				return
			case <-tk.C:
				if c.WriteControl(websocket.PongMessage, nil, time.Now().Add(time.Second)) != nil {
					return
				}
			}
		}
	}()
	_ = c.SetReadDeadline(time.Now().Add(3 * time.Second))
	start := time.Now()
	_, _, err = c.ReadMessage()
	if ne, ok := err.(net.Error); ok && ne.Timeout() {
		t.Fatalf("relay kept the connection open %v on unsolicited pongs", time.Since(start))
	}
	if err == nil {
		t.Fatal("unexpected message")
	}
}

// Several subscribers that never read must not add up to a slow OK: each one
// used to cost the publisher up to WriteWait (Tron, #3231 note 3).
func TestManyStalledReadersDoNotDelayOK(t *testing.T) {
	_, url := newHardeningRelay(t, func(rl *khatru.Relay) {
		rl.WriteWait = 3 * time.Second
		rl.MaxMessageSize = 1 << 20
	})
	d := websocket.Dialer{
		ReadBufferSize: 512,
		NetDial: func(network, addr string) (net.Conn, error) {
			c, err := net.Dial(network, addr)
			if tc, ok := c.(*net.TCPConn); ok {
				_ = tc.SetReadBuffer(4096)
			}
			return c, err
		},
	}
	for i := 0; i < 5; i++ {
		c, _, err := d.Dial(url, nil)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		if err := c.WriteJSON([]any{"REQ", "s", map[string]any{"kinds": []int{1}, "limit": 0}}); err != nil {
			t.Fatal(err)
		}
	}
	time.Sleep(100 * time.Millisecond)

	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	pub, err := nostr.RelayConnect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer pub.Close()
	sk := nostr.GeneratePrivateKey()
	big := strings.Repeat("x", 200<<10)
	for i := 0; i < 40; i++ {
		ev := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: big, Tags: nostr.Tags{{"i", string(rune('a' + i%26))}}}
		_ = ev.Sign(sk)
		start := time.Now()
		pctx, pcancel := context.WithTimeout(ctx, 30*time.Second)
		err := pub.Publish(pctx, ev)
		pcancel()
		if err != nil {
			t.Fatalf("publish %d: %v", i, err)
		}
		if took := time.Since(start); took > 2*time.Second {
			t.Fatalf("publish %d took %v: stalled subscribers held the OK", i, took)
		}
	}
}

// A COUNT the read gates refuse gets CLOSED with the reason and an AUTH
// challenge, not COUNT 0 (Tron, #3231 should-fix 2).
func TestRefusedCountGetsClosedNotZero(t *testing.T) {
	_, url := newHardeningRelay(t, func(rl *khatru.Relay) {
		rl.CountEvents = append(rl.CountEvents, func(context.Context, nostr.Filter) (int64, error) { return 7, nil })
		rl.RejectCountFilter = append(rl.RejectCountFilter, func(ctx context.Context, f nostr.Filter) (bool, string) {
			if khatru.GetAuthed(ctx) == "" {
				return true, "auth-required: sign in to count"
			}
			return false, ""
		})
	})
	c, _, err := websocket.DefaultDialer.Dial(url, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if err := c.WriteJSON([]any{"COUNT", "c1", map[string]any{"kinds": []int{1}}}); err != nil {
		t.Fatal(err)
	}
	_ = c.SetReadDeadline(time.Now().Add(3 * time.Second))
	var sawAuth, sawClosed bool
	for !sawClosed {
		var msg []json.RawMessage
		if err := c.ReadJSON(&msg); err != nil {
			t.Fatalf("read: %v (auth %v)", err, sawAuth)
		}
		var label string
		_ = json.Unmarshal(msg[0], &label)
		switch label {
		case "AUTH":
			sawAuth = true
		case "CLOSED":
			sawClosed = true
			var reason string
			_ = json.Unmarshal(msg[2], &reason)
			if !strings.HasPrefix(reason, "auth-required:") {
				t.Fatalf("CLOSED reason %q", reason)
			}
		case "COUNT":
			t.Fatalf("refused COUNT answered with %s", msg[2])
		}
	}
	if !sawAuth {
		t.Fatal("no AUTH challenge before CLOSED auth-required")
	}
}
