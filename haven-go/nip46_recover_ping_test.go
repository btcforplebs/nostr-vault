package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip44"
	"github.com/nbd-wtf/go-nostr/nip46"
)

// fakeDoor is a signer behind a door with Meshign's rules: a reply goes only
// to a connection that sent a signed request from its client and has a
// subscription open; otherwise it is held, and replayed once such a
// connection turns up. With `relay` it is a normal relay with memory instead:
// any REQ gets the stored replies.
type fakeDoor struct {
	url, signerSK, signerPK string
	relay                   bool
	signTakes               time.Duration

	mu     sync.Mutex
	conns  map[*doorConn]bool
	held   []nostr.Event
	pings  int
	signs  int
	hang   bool // new sockets are accepted and never answered
	refuse bool // new sockets are turned away
	signC  chan struct{}
}

type doorConn struct {
	ws      *websocket.Conn
	subs    map[string]bool
	clients map[string]bool
}

func newFakeDoor(t *testing.T) *fakeDoor {
	d := &fakeDoor{signerSK: nostr.GeneratePrivateKey(), conns: map[*doorConn]bool{}, signC: make(chan struct{}, 8)}
	d.signerPK, _ = nostr.GetPublicKey(d.signerSK)
	up := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	quit := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		d.mu.Lock()
		hang, refuse := d.hang, d.refuse
		d.mu.Unlock()
		if refuse {
			http.Error(w, "down", http.StatusServiceUnavailable)
			return
		}
		if hang {
			<-quit
			return
		}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		d.serve(&doorConn{ws: ws, subs: map[string]bool{}, clients: map[string]bool{}})
	}))
	t.Cleanup(func() { close(quit); d.drop(false); srv.Close() })
	d.url = "ws" + strings.TrimPrefix(srv.URL, "http")
	return d
}

func (d *fakeDoor) serve(c *doorConn) {
	d.mu.Lock()
	d.conns[c] = true
	d.mu.Unlock()
	defer func() {
		d.mu.Lock()
		delete(d.conns, c)
		d.mu.Unlock()
		c.ws.Close()
	}()
	for {
		_, data, err := c.ws.ReadMessage()
		if err != nil {
			return
		}
		var msg []json.RawMessage
		var verb string
		if json.Unmarshal(data, &msg) != nil || len(msg) < 2 || json.Unmarshal(msg[0], &verb) != nil {
			continue
		}
		switch verb {
		case "REQ", "CLOSE":
			var sub string
			json.Unmarshal(msg[1], &sub)
			d.mu.Lock()
			if verb == "CLOSE" {
				delete(c.subs, sub)
			} else {
				c.subs[sub] = true
				if d.relay {
					d.replay(c)
				}
				c.ws.WriteJSON([]any{"EOSE", sub})
				d.replay(c)
			}
			d.mu.Unlock()
		case "EVENT":
			var ev nostr.Event
			json.Unmarshal(msg[1], &ev)
			if ok, _ := ev.CheckSignature(); !ok {
				continue
			}
			d.mu.Lock()
			c.ws.WriteJSON([]any{"OK", ev.ID, true, ""})
			c.clients[ev.PubKey] = true
			d.replay(c)
			d.mu.Unlock()
			go d.answer(ev)
		}
	}
}

// replay sends c what it may have; d.mu is held.
func (d *fakeDoor) replay(c *doorConn) {
	var keep []nostr.Event
	for _, r := range d.held {
		if !d.send(c, r) || d.relay {
			keep = append(keep, r)
		}
	}
	d.held = keep
}

func (d *fakeDoor) send(c *doorConn, r nostr.Event) bool {
	if !d.relay && !c.clients[r.Tags[0][1]] {
		return false
	}
	for sub := range c.subs {
		c.ws.WriteJSON([]any{"EVENT", sub, r})
	}
	return len(c.subs) > 0
}

func (d *fakeDoor) answer(ev nostr.Event) {
	key, _ := nip44.GenerateConversationKey(ev.PubKey, d.signerSK)
	plain, err := nip44.Decrypt(ev.Content, key)
	if err != nil {
		return
	}
	var req nip46.Request
	json.Unmarshal([]byte(plain), &req)
	result := "pong"
	d.mu.Lock()
	takes := d.signTakes
	if req.Method == "ping" {
		d.pings++
	} else {
		d.signs++
	}
	d.mu.Unlock()
	if req.Method == "sign_event" {
		d.signC <- struct{}{}
		time.Sleep(takes)
		var e nostr.Event
		json.Unmarshal([]byte(req.Params[0]), &e)
		e.Sign(d.signerSK)
		result = e.String()
	}
	body, _ := json.Marshal(nip46.Response{ID: req.ID, Result: result})
	content, _ := nip44.Encrypt(string(body), key)
	r := nostr.Event{Kind: nostr.KindNostrConnect, CreatedAt: nostr.Now(), Content: content, Tags: nostr.Tags{{"p", ev.PubKey}}}
	r.Sign(d.signerSK)
	d.mu.Lock()
	defer d.mu.Unlock()
	sent := false
	for c := range d.conns {
		sent = d.send(c, r) || sent
	}
	if !sent || d.relay {
		d.held = append(d.held, r)
	}
}

// drop closes every socket; hang keeps new ones from ever opening.
func (d *fakeDoor) drop(hang bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.hang = hang
	for c := range d.conns {
		delete(d.conns, c)
		c.ws.Close()
	}
}

func (d *fakeDoor) counts() (pings, signs int) {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.pings, d.signs
}

// session is a signed-in bunker session on the door, its first look for a
// missed reply after `look`.
func (d *fakeDoor) session(t *testing.T, mesh bool, look time.Duration) signerReplies {
	t.Helper()
	old := signRecoveryInterval
	signRecoveryInterval = look
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(func() { cancel(); signRecoveryInterval = old })
	pool := nostr.NewSimplePool(ctx)
	sk := nostr.GeneratePrivateKey()
	client := nip46.NewBunker(ctx, sk, d.signerPK, []string{d.url}, pool, func(string) {})
	if mesh {
		client.DisableNIP04() // what nip46NewBunker does for a mesh=1 link
	}
	if _, err := client.RPC(ctx, "get_public_key", nil); err != nil {
		t.Fatal(err)
	}
	return signerReplies{client: client, pool: pool, signer: d.signerPK, relays: []string{d.url}, clientSK: sk}
}

// sign runs one sign_event; duringSign, if set, runs once the signer has it.
func (d *fakeDoor) sign(t *testing.T, sess signerReplies, timeout time.Duration, duringSign func()) (time.Duration, error) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	req := nostr.Event{PubKey: d.signerPK, Kind: 1, CreatedAt: nostr.Now(), Content: "hello", Tags: nostr.Tags{}}
	evt := req
	start := time.Now()
	done := make(chan error, 1)
	go func() { done <- signWithRecovery(ctx, sess, &evt) }()
	if duringSign != nil {
		<-d.signC
		duringSign()
	}
	err := <-done
	took := time.Since(start)
	if err == nil {
		if bad := checkRemoteSigned(req, evt, d.signerPK); bad != nil {
			t.Fatal(bad)
		}
	}
	return took, err
}

// meshign issue 33, point 2: the socket drops while the signer works, and the
// door keeps the reply for a connection that proves the client.
func TestAReplyHeldAfterADropComesBackWithOnePing(t *testing.T) {
	d := newFakeDoor(t)
	d.signTakes = 100 * time.Millisecond
	sess := d.session(t, true, 300*time.Millisecond)
	took, err := d.sign(t, sess, 20*time.Second, func() { d.drop(false) })
	if err != nil {
		t.Fatalf("the held reply never came back: %v", err)
	}
	if took > 5*time.Second {
		t.Errorf("took %v", took)
	}
	time.Sleep(200 * time.Millisecond)
	if pings, signs := d.counts(); pings != 1 || signs != 2 { // get_public_key + one sign_event
		t.Errorf("pings=%d requests=%d, want 1 and 2", pings, signs)
	}
}

// The reply isn't there yet when the ping goes, and several looks follow.
func TestASlowSignerAfterADropGetsOnePing(t *testing.T) {
	d := newFakeDoor(t)
	d.signTakes = 2 * time.Second
	sess := d.session(t, true, 100*time.Millisecond)
	if _, err := d.sign(t, sess, 20*time.Second, func() { d.drop(false) }); err != nil {
		t.Fatal(err)
	}
	if pings, _ := d.counts(); pings != 1 {
		t.Errorf("pings=%d, want 1", pings)
	}
}

func TestASlowSignerWithNoDropGetsNoPing(t *testing.T) {
	d := newFakeDoor(t)
	d.signTakes = 2 * time.Second
	sess := d.session(t, true, 100*time.Millisecond)
	if _, err := d.sign(t, sess, 20*time.Second, nil); err != nil {
		t.Fatal(err)
	}
	if pings, _ := d.counts(); pings != 0 {
		t.Errorf("pings=%d, want 0", pings)
	}
}

func TestASignerOnRelaysNeverGetsAPing(t *testing.T) {
	d := newFakeDoor(t)
	d.relay = true
	d.signTakes = time.Second
	sess := d.session(t, false, 100*time.Millisecond)
	if _, err := d.sign(t, sess, 20*time.Second, func() { d.drop(false) }); err != nil {
		t.Fatalf("a relay's stored reply was not found: %v", err)
	}
	if pings, _ := d.counts(); pings != 0 {
		t.Errorf("pings=%d, want 0", pings)
	}
}

// A dial that never gets an answer lasts 15 s in the pool, whatever the
// caller's ctx. It must not push a sign past its own timeout.
func TestAHangingDialDoesNotOutlastTheSignTimeout(t *testing.T) {
	t.Run("socket down before the sign", func(t *testing.T) {
		d := newFakeDoor(t)
		sess := d.session(t, true, 100*time.Millisecond)
		d.drop(true)
		time.Sleep(100 * time.Millisecond)
		if took, err := d.sign(t, sess, time.Second, nil); err == nil || took > 3*time.Second {
			t.Errorf("err=%v after %v, want a timeout after 1 s", err, took)
		}
	})
	t.Run("socket drops mid-sign", func(t *testing.T) {
		d := newFakeDoor(t)
		d.signTakes = 100 * time.Millisecond
		sess := d.session(t, true, 100*time.Millisecond)
		if took, err := d.sign(t, sess, time.Second, func() { d.drop(true) }); err == nil || took > 3*time.Second {
			t.Errorf("err=%v after %v, want a timeout after 1 s", err, took)
		}
	})
}

// Over 64 kB a sign goes out over NIP-04, whose reply the live listener of a
// mesh session drops: a ping would only use the held reply up.
func TestAnOversizedSignGetsNoPing(t *testing.T) {
	d := newFakeDoor(t)
	sess := d.session(t, true, 100*time.Millisecond)
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	big := followList(993, d.signerPK)
	time.AfterFunc(200*time.Millisecond, func() { d.drop(false) })
	if err := signWithRecovery(ctx, sess, &big); err == nil {
		t.Fatal("control: this door answers no NIP-04 request")
	}
	if pings, _ := d.counts(); pings != 0 {
		t.Errorf("pings=%d, want 0", pings)
	}
}

// SignEvent decodes the answer into its event's tags while a look compares a
// reply with the request's. Only `go test -race` sees them share an array.
func TestALookDoesNotShareTagsWithTheAnswer(t *testing.T) {
	d := newFakeDoor(t)
	d.relay = true // stores replies, so looks find one to compare
	sess := d.session(t, false, time.Millisecond)
	for i, end := 0, time.Now().Add(5*time.Second); time.Now().Before(end); i++ {
		d.mu.Lock()
		d.signTakes = time.Duration(i%10) * time.Millisecond
		d.held = nil
		d.mu.Unlock()
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		evt := nostr.Event{PubKey: d.signerPK, Kind: 1, CreatedAt: nostr.Now(), Tags: nostr.Tags{{"p", d.signerPK}, {"t", "a"}}}
		if err := signWithRecovery(ctx, sess, &evt); err != nil {
			t.Fatal(err)
		}
		<-d.signC
		time.Sleep(3 * time.Millisecond) // the answer may still be landing
		cancel()
	}
}

// The ping is over and the pool's own listener, which waits 3 s or more after
// a drop, isn't back when the signer answers. Several looks follow.
func TestAReplyAfterThePingIsNotLost(t *testing.T) {
	d := newFakeDoor(t)
	d.signTakes = time.Second
	sess := d.session(t, true, 100*time.Millisecond)
	took, err := d.sign(t, sess, 8*time.Second, func() { d.drop(false) })
	if err != nil {
		t.Fatalf("the reply was lost: %v", err)
	}
	if took > 2500*time.Millisecond {
		t.Errorf("took %v: it came by the pool's listener, not the kept one", took)
	}
	if pings, _ := d.counts(); pings != 1 {
		t.Errorf("pings=%d, want 1", pings)
	}
}

// Another request proves the new socket before this sign's own look: the look
// must not use the held reply up.
func TestALookOnASocketAnotherRequestProved(t *testing.T) {
	d := newFakeDoor(t)
	d.signTakes = 500 * time.Millisecond
	sess := d.session(t, true, time.Second)
	_, err := d.sign(t, sess, 8*time.Second, func() {
		d.drop(false)
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		time.Sleep(50 * time.Millisecond)
		if err := sess.client.Ping(ctx); err != nil {
			t.Error(err)
		}
	})
	if err != nil {
		t.Fatalf("the reply was lost: %v", err)
	}
}

// replySubs is how many reply subscriptions the door has open.
func (d *fakeDoor) replySubs() int {
	d.mu.Lock()
	defer d.mu.Unlock()
	n := 0
	for c := range d.conns {
		for sub := range c.subs {
			if strings.Contains(sub, "bunker46reply") {
				n++
			}
		}
	}
	return n
}

func listenersLeft() int {
	b := make([]byte, 1<<22)
	return strings.Count(string(b[:runtime.Stack(b, true)]), "ListenUntil(")
}

func TestTheKeptSubscriptionEndsWithTheSign(t *testing.T) {
	gone := func(t *testing.T, d *fakeDoor) {
		t.Helper()
		for i := 0; i < 100; i++ {
			if d.replySubs() == 0 && listenersLeft() == 0 {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Errorf("left open: %d subscriptions, %d listeners", d.replySubs(), listenersLeft())
	}
	for name, limit := range map[string]time.Duration{"answered": 8 * time.Second, "timed out": 700 * time.Millisecond} {
		t.Run(name, func(t *testing.T) {
			d := newFakeDoor(t)
			d.signTakes = time.Second
			sess := d.session(t, true, 100*time.Millisecond)
			_, err := d.sign(t, sess, limit, func() {
				d.drop(false)
				time.Sleep(500 * time.Millisecond) // a few looks later
				if subs, l := d.replySubs(), listenersLeft(); subs != 1 || l != 1 {
					t.Errorf("%d subscriptions and %d listeners, want 1 and 1", subs, l)
				}
			})
			if (err == nil) != (name == "answered") {
				t.Errorf("err=%v", err)
			}
			gone(t, d)
		})
	}
	t.Run("door gone", func(t *testing.T) {
		d := newFakeDoor(t)
		d.signTakes = 100 * time.Millisecond
		sess := d.session(t, true, 100*time.Millisecond)
		if _, err := d.sign(t, sess, time.Second, func() {
			d.mu.Lock()
			d.refuse = true
			d.mu.Unlock()
			d.drop(false)
		}); err == nil {
			t.Error("signed with no door")
		}
		gone(t, d)
	})
}
