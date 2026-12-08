package nip46

import (
	"context"
	stdjson "encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip44"
	"github.com/puzpuzpuz/xsync/v3"
)

// cutRelay is a tiny relay that is also the signer. It stores nothing (kind
// 24133 is ephemeral): an answer reaches only the subscriptions open at the
// moment the signer sends it, which it does right away, like a real bunker.
type cutRelay struct {
	t         *testing.T
	signerSK  string
	signerPK  string
	mu        sync.Mutex
	conns     map[*websocket.Conn]map[string]nostr.Filters
	requests  int
	answered  int
	srv       *httptest.Server
	connCount int
}

func newCutRelay(t *testing.T) *cutRelay {
	sk := nostr.GeneratePrivateKey()
	pk, _ := nostr.GetPublicKey(sk)
	r := &cutRelay{t: t, signerSK: sk, signerPK: pk, conns: map[*websocket.Conn]map[string]nostr.Filters{}}
	r.srv = httptest.NewServer(http.HandlerFunc(r.serve))
	t.Cleanup(r.srv.Close)
	return r
}

func (r *cutRelay) url() string { return "ws" + strings.TrimPrefix(r.srv.URL, "http") }

func (r *cutRelay) serve(w http.ResponseWriter, req *http.Request) {
	c, err := websocket.Accept(w, req, nil)
	if err != nil {
		return
	}
	r.mu.Lock()
	r.conns[c] = map[string]nostr.Filters{}
	r.connCount++
	r.mu.Unlock()
	defer func() {
		r.mu.Lock()
		delete(r.conns, c)
		r.mu.Unlock()
		c.CloseNow()
	}()
	ctx := context.Background()
	for {
		_, data, err := c.Read(ctx)
		if err != nil {
			return
		}
		var raw []stdjson.RawMessage
		if stdjson.Unmarshal(data, &raw) != nil || len(raw) < 2 {
			continue
		}
		var typ string
		stdjson.Unmarshal(raw[0], &typ)
		switch typ {
		case "REQ":
			var id string
			stdjson.Unmarshal(raw[1], &id)
			fs := nostr.Filters{}
			for _, f := range raw[2:] {
				var filter nostr.Filter
				if stdjson.Unmarshal(f, &filter) == nil {
					fs = append(fs, filter)
				}
			}
			r.mu.Lock()
			r.conns[c][id] = fs
			r.mu.Unlock()
			r.write(c, []any{"EOSE", id})
		case "CLOSE":
			var id string
			stdjson.Unmarshal(raw[1], &id)
			r.mu.Lock()
			delete(r.conns[c], id)
			r.mu.Unlock()
		case "EVENT":
			var evt nostr.Event
			if stdjson.Unmarshal(raw[1], &evt) != nil {
				continue
			}
			r.write(c, []any{"OK", evt.ID, true, ""})
			r.answer(evt)
		}
	}
}

func (r *cutRelay) write(c *websocket.Conn, msg []any) {
	b, _ := stdjson.Marshal(msg)
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	c.Write(ctx, websocket.MessageText, b)
}

// answer plays the signer: decrypt the request, send the reply once.
func (r *cutRelay) answer(evt nostr.Event) {
	if evt.Kind != nostr.KindNostrConnect || evt.Tags.GetFirst([]string{"p", r.signerPK}) == nil {
		return
	}
	ck, _ := nip44.GenerateConversationKey(evt.PubKey, r.signerSK)
	plain, err := nip44.Decrypt(evt.Content, ck)
	if err != nil {
		return
	}
	var req Request
	if json.Unmarshal([]byte(plain), &req) != nil {
		return
	}
	resp, _ := json.Marshal(Response{ID: req.ID, Result: "pong"})
	content, _ := nip44.Encrypt(string(resp), ck)
	reply := nostr.Event{Kind: nostr.KindNostrConnect, CreatedAt: nostr.Now(), Content: content, Tags: nostr.Tags{{"p", evt.PubKey}}}
	reply.Sign(r.signerSK)

	r.mu.Lock()
	r.requests++
	type target struct {
		c  *websocket.Conn
		id string
	}
	var to []target
	for c, subs := range r.conns {
		for id, fs := range subs {
			if fs.Match(&reply) {
				to = append(to, target{c, id})
			}
		}
	}
	r.answered++
	r.mu.Unlock()
	for _, x := range to {
		r.write(x.c, []any{"EVENT", x.id, reply})
	}
}

// cut drops every open socket, like the phone going to sleep or changing network.
func (r *cutRelay) cut() {
	r.mu.Lock()
	var cs []*websocket.Conn
	for c := range r.conns {
		cs = append(cs, c)
	}
	r.mu.Unlock()
	for _, c := range cs {
		c.CloseNow()
	}
}

// The first request after the bunker socket dies used to lose its answer: the
// long listener was still in the pool's reconnect backoff when the signer
// replied, and kind 24133 isn't stored. Each request now listens first.
func TestFirstRequestAfterSocketCutIsAnswered(t *testing.T) {
	relay := newCutRelay(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	clientSK := nostr.GeneratePrivateKey()
	bunker := NewBunker(ctx, clientSK, relay.signerPK, []string{relay.url()}, nostr.NewSimplePool(ctx), func(string) {})

	call := func(name string) {
		t.Helper()
		cctx, ccancel := context.WithTimeout(ctx, 2500*time.Millisecond)
		defer ccancel()
		start := time.Now()
		res, err := bunker.RPC(cctx, "ping", nil)
		if err != nil || res != "pong" {
			t.Fatalf("%s: got %q, %v after %s", name, res, err, time.Since(start).Round(time.Millisecond))
		}
	}

	time.Sleep(200 * time.Millisecond) // long listener up
	call("baseline")
	call("baseline again")

	relay.cut()
	// let the client notice the dead socket (the pool's resubscribe waits 3 s)
	time.Sleep(300 * time.Millisecond)
	call("first after socket died")
	call("redo")
}

// Two answers to one request (long listener + the request's own sub, or two
// relays) must not block or panic: the second is dropped.
func TestDuplicateReplyIsDroppedOnce(t *testing.T) {
	b := &BunkerClient{
		listeners:     xsync.NewMapOf[string, chan Response](),
		expectingAuth: xsync.NewMapOf[string, struct{}](),
		seenReplies:   xsync.NewMapOf[string, struct{}](),
		onAuth:        func(string) {},
	}
	sk := nostr.GeneratePrivateKey()
	pk, _ := nostr.GetPublicKey(sk)
	ck, _ := nip44.GenerateConversationKey(pk, sk)
	ch := make(chan Response, 1)
	b.listeners.Store("x", ch)

	mk := func(result string) *nostr.Event {
		content, _ := nip44.Encrypt(`{"id":"x","result":"`+result+`"}`, ck)
		e := &nostr.Event{Kind: nostr.KindNostrConnect, CreatedAt: nostr.Now(), Content: content}
		e.Sign(sk)
		return e
	}
	first := mk("a")
	done := make(chan struct{})
	go func() {
		b.handleReply(first, nil, ck)
		b.handleReply(first, nil, ck)   // same event again: skipped
		b.handleReply(mk("b"), nil, ck) // another answer, waiter full: dropped
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("handleReply blocked on a second answer")
	}
	if got := (<-ch).Result; got != "a" {
		t.Fatalf("got %q, want first answer", got)
	}
}
