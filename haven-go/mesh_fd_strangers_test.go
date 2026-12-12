//go:build !(js && wasm)

package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/nbd-wtf/go-nostr"
)

// Strangers on the fd port (mesh_fd_strangers.go): the mesh door while the
// phone shares, closed otherwise; paired devices keep the relay.

// openStrangerDoor opens the door for one test and shuts it after.
func openStrangerDoor(t *testing.T, maxBytes int64) {
	t.Helper()
	setMeshFdStrangers(0)
	// Tests that call admit by hand never release: start each test with
	// the door empty (in the app every admit has a connection that releases).
	meshFdStrangers.mu.Lock()
	meshFdStrangers.open = 0
	meshFdStrangers.mu.Unlock()
	setMeshFdStrangers(maxBytes)
	t.Cleanup(func() { setMeshFdStrangers(0) })
}

// srcListener: a real TCP listener whose connections claim the fd source the
// test chose for the dialing port.
type srcListener struct {
	net.Listener
	mu  sync.Mutex
	src map[int]netip.Addr
}

func (l *srcListener) Accept() (net.Conn, error) {
	c, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}
	// dialAs records the port after Dial returns, which may be after this
	// Accept: wait for it.
	port := c.RemoteAddr().(*net.TCPAddr).Port
	var src netip.Addr
	for deadline := time.Now().Add(2 * time.Second); time.Now().Before(deadline); time.Sleep(time.Millisecond) {
		l.mu.Lock()
		src = l.src[port]
		l.mu.Unlock()
		if src.IsValid() {
			break
		}
	}
	return addrConn{Conn: c, remote: net.TCPAddrFromAddrPort(netip.AddrPortFrom(src, uint16(port)))}, nil
}

// dialAs opens a TCP connection that the server will see as coming from src.
func (l *srcListener) dialAs(src netip.Addr) (net.Conn, error) {
	c, err := net.Dial("tcp", l.Addr().String())
	if err != nil {
		return nil, err
	}
	l.mu.Lock()
	l.src[c.LocalAddr().(*net.TCPAddr).Port] = src
	l.mu.Unlock()
	return c, nil
}

// startFdPort runs the fd port as startFdServer builds it, in front of the
// test haven's handler as cshared builds it (copy v2 + the relay).
func startFdPort(t *testing.T) *srcListener {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	sl := &srcListener{Listener: ln, src: map[int]netip.Addr{}}
	mux := http.NewServeMux()
	mux.Handle("/copy/v2/", copyV2)
	mux.HandleFunc("/", dynamicRelayHandler)
	c := &relayCycle{}
	srv := &http.Server{Handler: meshFdHandler(mux), ConnContext: meshFdConnContext}
	go srv.Serve(c.trackConns(newMeshListener(meshFdListener{sl})))
	t.Cleanup(func() { srv.Close(); meshFdCloseWhere(func(*meshFdConn) bool { return true }) })
	return sl
}

func (l *srcListener) client(src netip.Addr) *http.Client {
	return &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{
		DisableKeepAlives: true,
		DialContext:       func(context.Context, string, string) (net.Conn, error) { return l.dialAs(src) },
	}}
}

func (l *srcListener) ws(t *testing.T, src netip.Addr, path string) (*meshWS, error) {
	t.Helper()
	d := websocket.Dialer{NetDial: func(string, string) (net.Conn, error) { return l.dialAs(src) }, HandshakeTimeout: 5 * time.Second}
	c, _, err := d.Dial("ws://"+l.Addr().String()+path, nil)
	if err != nil {
		return nil, err
	}
	t.Cleanup(func() { c.Close() })
	return &meshWS{t: t, c: c}, nil
}

// The whole model: with the door open a stranger reads the outbox and
// nothing else, can't write as itself, can't reach copy v2, /chat or
// /private; a paired device still reaches copy v2. With the door shut the
// stranger is closed at accept.
func TestFdStrangerGetsTheMeshDoorOnlyWhileSharing(t *testing.T) {
	h := startHaven(t)
	vault, phone, stranger := newTestKey(t), newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	note := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "public post"}
	note.Sign(h.ownerSK)
	if err := outboxDB.SaveEvent(context.Background(), &note); err != nil {
		t.Fatal(err)
	}
	fd := startFdPort(t)
	strangerFd := fdOf(t, stranger.pk)
	setMeshFdStrangers(0)

	// Door shut: no websocket, no HTTP.
	if _, err := fd.ws(t, strangerFd, "/"); err == nil {
		t.Fatal("door shut: a stranger opened a websocket")
	}
	if _, err := fd.client(strangerFd).Get("http://x/"); err == nil {
		t.Fatal("door shut: a stranger got an HTTP answer")
	}

	openStrangerDoor(t, 1<<30)
	ws, err := fd.ws(t, strangerFd, "/")
	if err != nil {
		t.Fatalf("door open: stranger's websocket: %v", err)
	}
	evs, closed := ws.req("r", nostr.Filter{Kinds: []int{1}, Authors: []string{h.owner}})
	if closed != "" || len(evs) != 1 || evs[0].ID != note.ID {
		t.Fatalf("stranger reading the outbox: %d events, closed %q", len(evs), closed)
	}
	own := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "not the owner"}
	own.Sign(stranger.sk)
	if ok, msg := ws.publish(own); ok {
		t.Fatalf("stranger wrote its own note to the outbox (%q)", msg)
	}

	for _, p := range []string{"/chat", "/private"} {
		if _, err := fd.ws(t, strangerFd, p); err == nil {
			t.Errorf("stranger opened a websocket on %s", p)
		}
	}
	resp, err := fd.client(strangerFd).Post("http://x/copy/v2/start", "application/json", strings.NewReader("{}"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("stranger reached copy v2: %d", resp.StatusCode)
	}

	// The paired phone still reaches copy v2 (a 4xx from copy v2 itself for
	// the empty body, never the door's 404).
	resp, err = fd.client(fdOf(t, phone.pk)).Post("http://x/copy/v2/start", "application/json", strings.NewReader("{}"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		t.Fatal("paired phone refused at copy v2 (404)")
	}

	// Shutting the door cuts the stranger's open websocket.
	setMeshFdStrangers(0)
	_ = ws.c.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, _, err := ws.c.ReadMessage(); err == nil {
		t.Fatal("stranger's websocket survived the door shutting")
	}
}

// acceptAs runs the gate on one connection from src: the client end, or nil
// when the gate closed it.
func acceptAs(t *testing.T, gate meshFdListener, pl *pipeListener, src netip.Addr) (net.Conn, *meshFdConn) {
	t.Helper()
	client := make(chan net.Conn, 1)
	go func() { client <- pl.dial(src) }()
	got := make(chan net.Conn, 1)
	go func() {
		c, err := gate.Accept()
		if err == nil {
			got <- c
		}
	}()
	cl := <-client
	select {
	case c := <-got:
		return cl, c.(*meshFdConn)
	case <-time.After(200 * time.Millisecond):
		pl.Close() // stop the Accept loop
		return nil, nil
	}
}

func TestFdStrangerCaps(t *testing.T) {
	vault, phone := newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	prevSlots, prevOpen := meshFdStrangerSlots, meshFdPerStrangerOpen
	meshFdStrangerSlots, meshFdPerStrangerOpen = 3, 2
	t.Cleanup(func() { meshFdStrangerSlots, meshFdPerStrangerOpen = prevSlots, prevOpen })
	openStrangerDoor(t, 1<<30)

	a, b := fdOf(t, newTestKey(t).pk), fdOf(t, newTestKey(t).pk)
	pl := newPipeListener()
	gate := meshFdListener{pl}
	var conns []*meshFdConn
	var clients []net.Conn
	for _, src := range []netip.Addr{a, a, b} {
		cl, c := acceptAs(t, gate, pl, src)
		if c == nil {
			t.Fatalf("stranger %s refused under the caps", src)
		}
		conns, clients = append(conns, c), append(clients, cl)
	}
	// One source holds at most 2; the door holds at most 3.
	if _, c := acceptAs(t, gate, pl, a); c != nil {
		t.Fatal("a third connection from one stranger was taken")
	}
	pl = newPipeListener()
	gate = meshFdListener{pl}
	if _, c := acceptAs(t, gate, pl, fdOf(t, newTestKey(t).pk)); c != nil {
		t.Fatal("a fourth stranger was taken with the door full")
	}
	// A paired device never needs a stranger slot.
	pl = newPipeListener()
	gate = meshFdListener{pl}
	if _, c := acceptAs(t, gate, pl, fdOf(t, phone.pk)); c == nil || c.mesh != phone.pk {
		t.Fatal("paired phone refused with the strangers' door full")
	}
	// A pairing change does not sweep strangers out; closing frees the slot.
	meshFdSweep()
	_ = clients[0].SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	_, err := clients[0].Read(make([]byte, 1))
	if ne, ok := err.(net.Error); !ok || !ne.Timeout() {
		t.Fatalf("a pairing sweep cut a stranger: %v", err)
	}
	conns[2].Close()
	pl = newPipeListener()
	gate = meshFdListener{pl}
	if _, c := acceptAs(t, gate, pl, b); c == nil {
		t.Fatal("freed slot not reusable")
	}
}

// Budgets: per source and per session, both ways; spent means closed.
func TestFdStrangerBudgets(t *testing.T) {
	prev := meshFdPerStrangerBytes
	meshFdPerStrangerBytes = 100
	t.Cleanup(func() { meshFdPerStrangerBytes = prev })
	openStrangerDoor(t, 150)
	d := meshFdStrangers
	d.sleep = func(time.Duration) {}
	t.Cleanup(func() { d.sleep = nil })

	a, b := fdOf(t, newTestKey(t).pk), fdOf(t, newTestKey(t).pk)
	sa, okA := d.admit(a)
	sb, okB := d.admit(b)
	if !okA || !okB {
		t.Fatal("not admitted")
	}
	server, client := net.Pipe()
	sc := newFdStrangerConn(server, a, d, sa)
	t.Cleanup(func() { sc.Close() })
	go io.Copy(io.Discard, client)
	if _, err := sc.Write(make([]byte, 100)); err != nil {
		t.Fatalf("within budget: %v", err)
	}
	if _, err := sc.Write([]byte{1}); err == nil {
		t.Fatal("write past one stranger's budget went through")
	}
	if _, ok := d.admit(a); ok {
		t.Fatal("a stranger past its budget got a new connection")
	}
	if _, ok := d.spend(b, sb, 50); !ok {
		t.Fatal("second stranger refused within the session total")
	}
	if _, ok := d.spend(b, sb, 1); ok {
		t.Fatal("session total (150) not enforced")
	}
	if got := meshFdStrangersMoved(); got != 150 {
		t.Fatalf("moved %d, want 150", got)
	}
	// A new session starts from zero.
	setMeshFdStrangers(0)
	setMeshFdStrangers(150)
	if _, ok := d.admit(a); !ok || meshFdStrangersMoved() != 0 {
		t.Fatal("a new sharing session kept the old counters")
	}
}

// The shared rate: past one second's burst, bytes wait their turn.
func TestFdStrangerRate(t *testing.T) {
	openStrangerDoor(t, 1<<40)
	d := meshFdStrangers
	now := time.Unix(1000, 0)
	d.now = func() time.Time { return now }
	t.Cleanup(func() { d.now = nil })
	src := fdOf(t, newTestKey(t).pk)
	sess, _ := d.admit(src)
	rate := int(meshFdStrangerRate)
	if w, _ := d.spend(src, sess, rate); w != 0 {
		t.Fatalf("first second's burst waited %v", w)
	}
	if w, _ := d.spend(src, sess, rate/2); w < 400*time.Millisecond || w > 600*time.Millisecond {
		t.Fatalf("half a second over the burst waited %v", w)
	}
	now = now.Add(10 * time.Second) // refills to one second's burst, no more
	if w, _ := d.spend(src, sess, rate/2); w != 0 {
		t.Fatalf("after a rest: waited %v", w)
	}
	if w, _ := d.spend(src, sess, rate); w == 0 {
		t.Fatal("burst grew past one second")
	}
}

func TestSetMeshFdStrangersCutsOnlyStrangers(t *testing.T) {
	vault, phone := newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	openStrangerDoor(t, 1<<30)
	pl := newPipeListener()
	gate := meshFdListener{pl}
	phoneC, _ := acceptAs(t, gate, pl, fdOf(t, phone.pk))
	strangerC, _ := acceptAs(t, gate, pl, fdOf(t, newTestKey(t).pk))
	if phoneC == nil || strangerC == nil {
		t.Fatal("not admitted")
	}
	setMeshFdStrangers(0)
	_ = strangerC.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := strangerC.Read(make([]byte, 1)); err == nil {
		t.Fatal("stranger not cut when the door shut")
	}
	_ = phoneC.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	_, err := phoneC.Read(make([]byte, 1))
	if ne, ok := err.(net.Error); !ok || !ne.Timeout() {
		t.Fatalf("paired phone cut when the door shut: %v", err)
	}
}

// shrinkFloor makes the idle floor testable: window w, min bytes n.
func shrinkFloor(t *testing.T, w time.Duration, n int64) {
	t.Helper()
	pw, pn := meshFdStrangerFloorWindow, meshFdStrangerFloorBytes
	meshFdStrangerFloorWindow, meshFdStrangerFloorBytes = w, n
	t.Cleanup(func() { meshFdStrangerFloorWindow, meshFdStrangerFloorBytes = pw, pn })
}

// The idle floor (strangers.rs FLOOR, Tron M1 on #3580): strangers that
// take nothing fill all 16 slots, then lose them within about two windows,
// and the 17th stranger gets in.
func TestFdStrangerIdleFloorFreesTheDoor(t *testing.T) {
	shrinkFloor(t, 500*time.Millisecond, 64)
	openStrangerDoor(t, 1<<30)
	var clients []net.Conn
	for i := 0; i < meshFdStrangerSlots/meshFdPerStrangerOpen; i++ {
		src := fdOf(t, newTestKey(t).pk)
		for j := 0; j < meshFdPerStrangerOpen; j++ {
			pl := newPipeListener()
			cl, c := acceptAs(t, meshFdListener{pl}, pl, src)
			if c == nil {
				t.Fatalf("idle stranger %d/%d refused while filling the door", i, j)
			}
			clients = append(clients, cl)
		}
	}
	pl := newPipeListener()
	if _, c := acceptAs(t, meshFdListener{pl}, pl, fdOf(t, newTestKey(t).pk)); c != nil {
		t.Fatal("a 17th stranger got in with the door full")
	}
	// Each idle stranger is cut within about two windows.
	for i, cl := range clients {
		_ = cl.SetReadDeadline(time.Now().Add(2 * time.Second))
		if _, err := cl.Read(make([]byte, 1)); err == nil {
			t.Fatalf("idle stranger %d read data", i)
		} else if ne, ok := err.(net.Error); ok && ne.Timeout() {
			t.Fatalf("idle stranger %d kept its slot past the floor", i)
		}
	}
	deadline := time.Now().Add(time.Second)
	for {
		pl := newPipeListener()
		if _, c := acceptAs(t, meshFdListener{pl}, pl, fdOf(t, newTestKey(t).pk)); c != nil {
			c.Close()
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the 17th stranger still refused after the idle ones were cut")
		}
	}
}

// A stranger that keeps taking at least the floor keeps its connection; only
// bytes it took count, not bytes it sent.
func TestFdStrangerFloorKeepsATakingStranger(t *testing.T) {
	shrinkFloor(t, 100*time.Millisecond, 64)
	openStrangerDoor(t, 1<<30)
	d := meshFdStrangers
	src := fdOf(t, newTestKey(t).pk)
	sess, ok := d.admit(src)
	if !ok {
		t.Fatal("not admitted")
	}
	server, client := net.Pipe()
	sc := newFdStrangerConn(server, src, d, sess)
	t.Cleanup(func() { sc.Close(); client.Close() })
	go io.Copy(io.Discard, client)
	stop := time.Now().Add(500 * time.Millisecond)
	for time.Now().Before(stop) {
		if _, err := sc.Write(make([]byte, 32)); err != nil {
			t.Fatalf("a stranger taking past the floor was cut: %v", err)
		}
		time.Sleep(20 * time.Millisecond)
	}
	// It stops taking: cut.
	select {
	case <-sc.done:
	case <-time.After(time.Second):
		t.Fatal("a stranger that stopped taking was not cut")
	}
}

// A connection from an earlier session (Tron L1 on #3580): it is cut by the
// gate, it spends nothing in the new session, and its release leaves the new
// session's per-source count alone.
func TestFdStrangerStaleSession(t *testing.T) {
	openStrangerDoor(t, 1<<30)
	d := meshFdStrangers
	src := fdOf(t, newTestKey(t).pk)
	old, ok := d.admit(src)
	if !ok {
		t.Fatal("not admitted")
	}
	setMeshFdStrangers(0)
	setMeshFdStrangers(1 << 30)
	if d.current(old) {
		t.Fatal("old session still current after a reopen")
	}
	if _, ok := d.spend(src, old, 1); ok {
		t.Fatal("a stale-session connection spent in the new session")
	}
	for i := 0; i < meshFdPerStrangerOpen; i++ {
		if _, ok := d.admit(src); !ok {
			t.Fatalf("new session admit %d refused", i)
		}
	}
	d.release(src, old) // the stale connection closes now
	if _, ok := d.admit(src); ok {
		t.Fatal("a stale release gave the source an extra slot in the new session")
	}
}
