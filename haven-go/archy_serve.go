//go:build !(js && wasm)

package main

import (
	"bufio"
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// archyDevicesEvery: how often the paired set's file is looked at with no
// request to prompt it. This is how long a removed device's open connection,
// upload or download can last.
const archyDevicesEvery = time.Second

// archyServer is the engine's port in Archy mode.
type archyServer struct {
	// refresh takes in the paired set as it is now (havend's file), so a
	// device just added is let in, and one just removed is not.
	refresh func()

	mu    sync.Mutex
	conns map[string]map[*archyOpen]struct{} // device -> its requests and websockets
}

func newArchyServer(refresh func()) *archyServer {
	return &archyServer{refresh: refresh, conns: map[string]map[*archyOpen]struct{}{}}
}

func archyRefuse(w http.ResponseWriter, code int, why string) {
	w.Header().Set("Cache-Control", "no-store")
	http.Error(w, why, code)
}

// ServeHTTP admits a request only on a paired device's signature. What a
// device may then do is the mesh door's (mesh_door.go), plus deleting a blob.
func (s *archyServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	for _, h := range []string{"X-Forwarded-For", "X-Real-Ip", "X-Forwarded-Host", "X-Forwarded-Proto", "Forwarded"} {
		r.Header.Del(h) // a caller's to write, so never read
	}
	s.refresh()
	if strings.HasPrefix(r.URL.Path, "/copy/v2/") {
		// Its own signature and token checks decide. A token's request also
		// ends with its device.
		if hash, ok := copyV2.bearer(r); ok {
			done, ok := s.track(r, copyV2.tokenDevice(hash))
			if !ok {
				archyRefuse(w, http.StatusUnauthorized, "auth_refused")
				return
			}
			defer done()
		}
		copyV2.ServeHTTP(w, r)
		return
	}

	key := archyTokenKey(r)
	if _, account := whitelist()[key]; account {
		archyRefuse(w, http.StatusForbidden, "the account key is not accepted here: sign with this device's mesh key")
		return
	}
	if !meshDevices.paired(key) {
		archyRefuse(w, http.StatusUnauthorized, "only a paired device may use this vault")
		return
	}
	if _, _, _, served := meshDeviceVerb(r); !served {
		http.NotFound(w, r)
		return
	}
	r = markMesh(r)
	r, code, why := withMeshDeviceAuth(r)
	if code != 0 {
		archyRefuse(w, code, why)
		return
	}
	if meshDeviceAuthIn(r.Context()) == nil {
		archyRefuse(w, http.StatusUnauthorized, "only a paired device may use this vault")
		return
	}
	r.RemoteAddr = archyDeviceAddr(key)
	done, ok := s.track(r, key)
	if !ok {
		archyRefuse(w, http.StatusUnauthorized, "only a paired device may use this vault")
		return
	}
	defer done()

	switch {
	case strings.EqualFold(r.Header.Get("Upgrade"), "websocket"):
		r.Header.Set("Upgrade", "websocket") // the door compares it exactly
		meshHandler(&archyWS{ResponseWriter: w, s: s, device: key}, r)
	case r.Method == http.MethodDelete && blossomBlobPathRe.MatchString(r.URL.Path):
		// The door has no delete. khatru picks websocket, NIP-11 and NIP-86
		// by header before the path.
		for _, h := range []string{"Upgrade", "Accept", "Content-Type"} {
			r.Header.Del(h)
		}
		dynamicRelayHandler(w, r)
	default:
		meshHandler(w, r)
	}
}

// archyOpen is a connection a device is using now.
type archyOpen struct{ net.Conn }

type archyConnKey struct{}

// connContext is the http.Server's ConnContext: track needs the connection.
func (s *archyServer) connContext(ctx context.Context, c net.Conn) context.Context {
	return context.WithValue(ctx, archyConnKey{}, c)
}

// track keeps r under its device until done is called, so removing the device
// ends it, however long its upload or download would still take. false: the
// device is not paired (any more).
func (s *archyServer) track(r *http.Request, device string) (done func(), ok bool) {
	c, _ := r.Context().Value(archyConnKey{}).(net.Conn)
	if c == nil {
		return nil, false // could not be ended, so not begun
	}
	o := &archyOpen{c}
	s.keep(device, o)
	// Removed since it was admitted: closeDevice may have run before keep.
	if !meshDevices.paired(device) {
		s.drop(device, o)
		return nil, false
	}
	if r.Body != nil && r.Body != http.NoBody {
		r.Body = &archyBody{ReadCloser: r.Body, device: device}
	}
	return func() { s.drop(device, o) }, true
}

// archyBody fails at its end when the device was removed meanwhile, so an
// upload whose last bytes were already here is not kept either.
type archyBody struct {
	io.ReadCloser
	device string
}

func (b *archyBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if err == io.EOF && !meshDevices.paired(b.device) {
		return 0, errArchyRemoved
	}
	return n, err
}

var errArchyRemoved = errors.New("the device was removed")

// archyWS hands the relay the websocket's connection and keeps it under its
// device: a websocket outlives its request.
type archyWS struct {
	http.ResponseWriter
	s      *archyServer
	device string
}

func (a *archyWS) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	c, rw, err := http.NewResponseController(a.ResponseWriter).Hijack()
	if err != nil {
		return nil, nil, err
	}
	kept := &archyConn{Conn: c, s: a.s, device: a.device, open: &archyOpen{c}}
	a.s.keep(a.device, kept.open)
	if !meshDevices.paired(a.device) { // as in track
		kept.Close()
		return nil, nil, errArchyRemoved
	}
	return kept, rw, nil
}

type archyConn struct {
	net.Conn
	s      *archyServer
	device string
	open   *archyOpen
}

func (c *archyConn) Close() error {
	c.s.drop(c.device, c.open)
	return c.Conn.Close()
}

func (s *archyServer) keep(device string, o *archyOpen) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conns[device] == nil {
		s.conns[device] = map[*archyOpen]struct{}{}
	}
	s.conns[device][o] = struct{}{}
}

func (s *archyServer) drop(device string, o *archyOpen) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.conns[device], o)
	if len(s.conns[device]) == 0 {
		delete(s.conns, device)
	}
}

// closeDevice ends everything device has open. Under the lock, so a
// connection whose request just ended is not closed on the next one's.
func (s *archyServer) closeDevice(device string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for o := range s.conns[device] {
		o.Conn.Close()
	}
}

// closeOnUnpair ends what a removed device has open, after its copy tokens
// are revoked (copyv2_server.go).
func (s *archyServer) closeOnUnpair() {
	prev := onMeshDeviceUnpaired
	onMeshDeviceUnpaired = func(device string) {
		if prev != nil {
			prev(device)
		}
		s.closeDevice(device)
	}
}

// listenArchy serves s on the engine's port, always on 127.0.0.1: only
// havend, in the same container, talks to it.
func listenArchy(ctx context.Context, s *archyServer, port int) error {
	addr := net.JoinHostPort("127.0.0.1", strconv.Itoa(port))
	srv := &http.Server{Addr: addr, Handler: s, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: time.Minute, MaxHeaderBytes: 64 << 10, ConnContext: s.connContext}
	go func() {
		t := time.NewTicker(archyDevicesEvery)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				s.refresh()
			}
		}
	}()
	log.Printf("🔗 listening at %s (Archy mode: paired devices only)", addr)
	return srv.ListenAndServe()
}
