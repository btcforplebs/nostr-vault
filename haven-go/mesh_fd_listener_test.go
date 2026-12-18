//go:build !(js && wasm)

package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

// The fd port's source gate (mesh_fd_listener.go). All keys are throwaway.

func fdOf(t *testing.T, keyHex string) netip.Addr {
	t.Helper()
	a, ok := fipsAddrOf(keyHex)
	if !ok {
		t.Fatalf("no fd address for %q", keyHex)
	}
	return a
}

// The generator key's address, pinned in fips-core's identity tests and in
// fips-apple docs/BRIDGE_CONTRACT.md.
func TestFipsAddrOfMatchesUpstreamVector(t *testing.T) {
	g := "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
	want := netip.MustParseAddr("fd13:2f39:a98c:31ba:addb:a652:5f5d:43f2")
	if got := fdOf(t, g); got != want {
		t.Fatalf("fd(generator) = %s, want %s", got, want)
	}
	for _, bad := range []string{"", "zz", g[:62], g + "00"} {
		if _, ok := fipsAddrOf(bad); ok {
			t.Fatalf("fipsAddrOf(%q) gave an address", bad)
		}
	}
}

func TestMeshFdAdmitsPairedDevice(t *testing.T) {
	vault, phone := newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	if got := meshFdAdmit(fdOf(t, phone.pk)); got != phone.pk {
		t.Fatalf("paired phone: admitted as %q, want %q", got, phone.pk)
	}
}

func TestMeshFdRefusesStrangers(t *testing.T) {
	vault, phone, stranger := newTestKey(t), newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	phoneFd := fdOf(t, phone.pk)
	b := phoneFd.As16()
	b[0] = 0xfc // same 120 bits, not an fd address
	for name, src := range map[string]netip.Addr{
		"stranger":          fdOf(t, stranger.pk),
		"the vault itself":  fdOf(t, vault.pk),
		"loopback":          netip.MustParseAddr("::1"),
		"ipv4":              netip.MustParseAddr("127.0.0.1"),
		"other prefix":      netip.AddrFrom16(b),
		"no address":        {},
		"near miss (1 bit)": flipLastBit(phoneFd),
	} {
		if got := meshFdAdmit(src); got != "" {
			t.Errorf("%s (%s): admitted as %q", name, src, got)
		}
	}
	// Unpairing shuts the device out for the next connection.
	if err := meshDevices.set(meshSetJSON(t, vault)); err != nil {
		t.Fatal(err)
	}
	if got := meshFdAdmit(phoneFd); got != "" {
		t.Fatalf("unpaired phone still admitted as %q", got)
	}
	// No vault key set yet: nobody.
	meshDevices = &meshDeviceSet{devices: map[string]string{phone.pk: "phone"}, seen: map[string]int64{}, now: time.Now}
	if got := meshFdAdmit(phoneFd); got != "" {
		t.Fatalf("admitted %q before the vault's own key was set", got)
	}
}

func flipLastBit(a netip.Addr) netip.Addr {
	b := a.As16()
	b[15] ^= 1
	return netip.AddrFrom16(b)
}

// A device set entry that still carries a FIPS Node binding (an older app
// build) admits nothing extra: the bound node key stays a stranger at the fd
// gate, signed by the device or by the account key alike, and no binding is
// kept across pushes.
func TestMeshFdIgnoresNodeBindings(t *testing.T) {
	vault, phone, node := newTestKey(t), newTestKey(t), newTestKey(t)
	owner := newTestKey(t)
	prevOwner := config.OwnerPubKey
	config.OwnerPubKey = owner.pk
	t.Cleanup(func() { config.OwnerPubKey = prevOwner })

	npub := func(pk string) string { n, _ := nip19.EncodePublicKey(pk); return n }
	binding := func(signer testKey) json.RawMessage {
		ev := nostr.Event{Kind: 30078, CreatedAt: nostr.Now(), Content: "",
			Tags: nostr.Tags{{"d", "nostrvault/fips-node-binding"}, {"node", npub(node.pk)}}}
		if err := ev.Sign(signer.sk); err != nil {
			t.Fatal(err)
		}
		raw, _ := json.Marshal(ev)
		return raw
	}
	set := func(devices ...map[string]any) {
		t.Helper()
		raw, _ := json.Marshal(map[string]any{"self": npub(vault.pk), "devices": devices})
		if err := meshDevices.set(string(raw)); err != nil {
			t.Fatal(err)
		}
	}
	prev := meshDevices
	meshDevices = &meshDeviceSet{devices: map[string]string{}, seen: map[string]int64{}, now: time.Now}
	t.Cleanup(func() { meshDevices = prev })

	// Signed by the paired device's mesh key.
	set(map[string]any{"npub": npub(phone.pk), "role": "phone", "binding": binding(phone)})
	if got := meshFdAdmit(fdOf(t, phone.pk)); got != phone.pk {
		t.Fatalf("paired phone: admitted as %q", got)
	}
	if got := meshFdAdmit(fdOf(t, node.pk)); got != "" {
		t.Fatalf("node key admitted through a binding: %q", got)
	}
	// The account key listed as a device and signing a binding.
	set(map[string]any{"npub": npub(owner.pk), "role": "phone", "binding": binding(owner)})
	if got := meshFdAdmit(fdOf(t, node.pk)); got != "" {
		t.Fatalf("node key admitted through an account-key binding: %q", got)
	}
	// Omitted on the next push: nothing was kept to win.
	set(map[string]any{"npub": npub(phone.pk), "role": "phone"})
	if got := meshFdAdmit(fdOf(t, node.pk)); got != "" {
		t.Fatalf("node key admitted after the binding was omitted: %q", got)
	}
}

// pipeListener hands out in-memory connections that claim a source address.
type pipeListener struct {
	conns chan net.Conn
	done  chan struct{}
}

type addrConn struct {
	net.Conn
	remote net.Addr
}

func (c addrConn) RemoteAddr() net.Addr { return c.remote }

func newPipeListener() *pipeListener {
	return &pipeListener{conns: make(chan net.Conn), done: make(chan struct{})}
}

func (l *pipeListener) Accept() (net.Conn, error) {
	select {
	case c := <-l.conns:
		return c, nil
	case <-l.done:
		return nil, net.ErrClosed
	}
}
func (l *pipeListener) Close() error {
	select {
	case <-l.done:
	default:
		close(l.done)
	}
	return nil
}
func (l *pipeListener) Addr() net.Addr { return &net.TCPAddr{IP: net.ParseIP("fd00::1"), Port: 1} }

// dial: a client end whose server end claims src as its source.
func (l *pipeListener) dial(src netip.Addr) net.Conn {
	server, client := net.Pipe()
	l.conns <- addrConn{Conn: server, remote: net.TCPAddrFromAddrPort(netip.AddrPortFrom(src, 40000))}
	return client
}

// The whole fd server stack as startFdServer builds it, minus the bind:
// a paired source gets the relay as the own-device port, a stranger's
// connection is closed before a byte is read.
func TestMeshFdServerAdmitsAndRefusesBySource(t *testing.T) {
	vault, phone, stranger := newTestKey(t), newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)

	type seen struct {
		peer    string
		ownPort bool
		xff     string
	}
	got := make(chan seen, 4)
	inner := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got <- seen{meshFdPeer(r), r.Context().Value(meshOwnPortKey{}) != nil, r.Header.Get("X-Forwarded-For")}
		io.WriteString(w, "vault")
	})
	c := &relayCycle{}
	pl := newPipeListener()
	srv := &http.Server{Handler: meshFdHandler(inner), ConnContext: meshFdConnContext}
	go srv.Serve(c.trackConns(newMeshListener(meshFdListener{pl})))
	t.Cleanup(func() { srv.Close() })

	// Paired phone: served, tagged with its mesh key, own-port rules on.
	conn := pl.dial(fdOf(t, phone.pk))
	io.WriteString(conn, "GET / HTTP/1.1\r\nHost: x\r\nX-Forwarded-For: 1.2.3.4\r\nConnection: close\r\n\r\n")
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		t.Fatalf("paired phone: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	conn.Close()
	if resp.StatusCode != 200 || string(body) != "vault" {
		t.Fatalf("paired phone: %d %q", resp.StatusCode, body)
	}
	s := <-got
	if s.peer != phone.pk || !s.ownPort || s.xff != "" {
		t.Fatalf("paired phone reached the relay as %+v", s)
	}

	// Stranger: closed at accept, the handler never runs.
	conn = pl.dial(fdOf(t, stranger.pk))
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	go io.WriteString(conn, "GET / HTTP/1.1\r\nHost: x\r\n\r\n")
	if _, err := conn.Read(make([]byte, 1)); !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrClosedPipe) {
		t.Fatalf("stranger's connection not closed: %v", err)
	}
	select {
	case s := <-got:
		t.Fatalf("stranger reached the relay: %+v", s)
	case <-time.After(100 * time.Millisecond):
	}
}

// The handler refuses a request that did not come through the gate, so the
// fd handler can never be served by mistake on an ungated listener.
func TestMeshFdHandlerRefusesUngated(t *testing.T) {
	ran := false
	h := meshFdHandler(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { ran = true }))
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.RemoteAddr = "[" + fdOf(t, newTestKey(t).pk).String() + "]:1"
	h.ServeHTTP(rec, req)
	if ran || rec.Code != http.StatusNotFound {
		t.Fatalf("ungated request: ran=%v code=%d", ran, rec.Code)
	}
}

// /copy/v2 takes gated fd requests, and still refuses an fd source that the
// gate did not admit.
func TestCopyV2AcceptsOnlyGatedFd(t *testing.T) {
	vault, phone := newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	src := "[" + fdOf(t, phone.pk).String() + "]:40000"

	req := httptest.NewRequest(http.MethodPost, "/copy/v2/start", strings.NewReader("{}"))
	req.RemoteAddr = src
	rec := httptest.NewRecorder()
	copyV2.ServeHTTP(rec, req)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("ungated fd source: %d, want 404", rec.Code)
	}

	req = httptest.NewRequest(http.MethodPost, "/copy/v2/start", strings.NewReader("{}"))
	req.RemoteAddr = src
	req = req.WithContext(meshFdConnContext(req.Context(), &meshFdConn{src: fdOf(t, phone.pk), mesh: phone.pk}))
	rec = httptest.NewRecorder()
	copyV2.ServeHTTP(rec, req)
	if rec.Code == http.StatusNotFound {
		t.Fatalf("gated fd request refused at the door (404)")
	}
}

func TestSetMeshFdListenValidates(t *testing.T) {
	prev := meshFdWant
	t.Cleanup(func() { meshFdWant = prev })
	for _, bad := range []struct {
		addr string
		port int
	}{{"127.0.0.1", 80}, {"::1", 80}, {"fe80::1%en0", 80}, {"fd00::1", 0}, {"fd00::1", 70000}, {"nope", 80}} {
		if err := setMeshFdListen(bad.addr, bad.port); err == nil {
			t.Errorf("setMeshFdListen(%q, %d) accepted", bad.addr, bad.port)
		}
	}
	if err := setMeshFdListen("fd13:2f39:a98c:31ba:addb:a652:5f5d:43f2", 4869); err != nil || !meshFdWant.IsValid() {
		t.Fatalf("valid fd address refused: %v", err)
	}
	if err := setMeshFdListen("", 0); err != nil || meshFdWant.IsValid() {
		t.Fatalf("empty address did not turn it off: %v", err)
	}
}

// Pairing is checked per request: a request on a connection admitted before
// its device was unpaired is refused (Tron, #3495 should-fix 1).
func TestMeshFdHandlerRechecksPairing(t *testing.T) {
	vault, phone := newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	served := 0
	h := meshFdHandler(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { served++ }))
	conn := &meshFdConn{src: fdOf(t, phone.pk), mesh: phone.pk} // not in meshFdOpen: no sweep
	do := func() int {
		req := httptest.NewRequest(http.MethodGet, "/", nil)
		req = req.WithContext(meshFdConnContext(req.Context(), conn))
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec.Code
	}
	if code := do(); code != 200 || served != 1 {
		t.Fatalf("paired: code %d served %d", code, served)
	}
	meshDevices.mu.Lock() // drop the phone without the sweep, as a racing unpair would
	delete(meshDevices.devices, phone.pk)
	meshDevices.mu.Unlock()
	if code := do(); code != http.StatusNotFound || served != 1 {
		t.Fatalf("after unpair: code %d served %d", code, served)
	}
}

// An open connection (a websocket never returns to the handler) is cut when
// its device is unpaired, and every one is cut when the fd port stops
// (Tron, #3495 should-fix 1 and low 2).
func TestMeshFdConnsCutOnUnpairAndStop(t *testing.T) {
	vault, phone, tablet := newTestKey(t), newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone, tablet)
	pl := newPipeListener()
	gate := meshFdListener{pl}
	accept := func(k testKey) net.Conn {
		t.Helper()
		var client net.Conn
		done := make(chan struct{})
		go func() { client = pl.dial(fdOf(t, k.pk)); close(done) }()
		if _, err := gate.Accept(); err != nil {
			t.Fatal(err)
		}
		<-done
		_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
		return client
	}
	closed := func(c net.Conn) bool {
		_, err := c.Read(make([]byte, 1))
		return errors.Is(err, io.EOF) || errors.Is(err, io.ErrClosedPipe)
	}
	phoneC, tabletC := accept(phone), accept(tablet)

	if err := meshDevices.set(meshSetJSON(t, vault, tablet)); err != nil {
		t.Fatal(err)
	}
	if !closed(phoneC) {
		t.Fatal("unpaired phone's open connection was not cut")
	}
	_ = tabletC.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	if closed(tabletC) {
		t.Fatal("still-paired tablet's connection was cut")
	}

	_ = tabletC.SetReadDeadline(time.Now().Add(2 * time.Second))
	c := &relayCycle{fdServer: &http.Server{}}
	c.stopFdServer()
	if !closed(tabletC) {
		t.Fatal("stopping the fd port left a connection open")
	}
	meshFdOpenMu.Lock()
	n := len(meshFdOpen)
	meshFdOpenMu.Unlock()
	if n != 0 {
		t.Fatalf("%d fd connections still tracked", n)
	}
}
