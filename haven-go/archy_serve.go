//go:build !(js && wasm)

package main

import (
	"bufio"
	"context"
	"errors"
	"log"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// archyDevicesEvery: how often the paired set's file is looked at with no
// request to prompt it. This is how long a removed device's open connection
// can last.
const archyDevicesEvery = time.Second

// archyServer is the engine's port in Archy mode.
type archyServer struct {
	// refresh takes in the paired set as it is now (havend's file), so a
	// device just added is let in, and one just removed is not.
	refresh func()

	mu    sync.Mutex
	conns map[string]map[net.Conn]struct{} // device -> its open websockets
}

func newArchyServer(refresh func()) *archyServer {
	return &archyServer{refresh: refresh, conns: map[string]map[net.Conn]struct{}{}}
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
		copyV2.ServeHTTP(w, r) // its own signature and token checks decide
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

// archyWS hands the relay the websocket's connection and keeps it under its
// device, so removing the device closes it.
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
	kept := &archyConn{Conn: c, s: a.s, device: a.device}
	a.s.keep(kept)
	// Removed since it was admitted: closeDevice may have run before keep.
	if !meshDevices.paired(a.device) {
		kept.Close()
		return nil, nil, errors.New("the device was removed")
	}
	return kept, rw, nil
}

type archyConn struct {
	net.Conn
	s      *archyServer
	device string
}

func (c *archyConn) Close() error {
	c.s.mu.Lock()
	delete(c.s.conns[c.device], c)
	if len(c.s.conns[c.device]) == 0 {
		delete(c.s.conns, c.device)
	}
	c.s.mu.Unlock()
	return c.Conn.Close()
}

func (s *archyServer) keep(c *archyConn) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conns[c.device] == nil {
		s.conns[c.device] = map[net.Conn]struct{}{}
	}
	s.conns[c.device][c] = struct{}{}
}

// closeDevice ends every websocket device has open.
func (s *archyServer) closeDevice(device string) {
	s.mu.Lock()
	var open []net.Conn
	for c := range s.conns[device] {
		open = append(open, c)
	}
	s.mu.Unlock()
	for _, c := range open {
		c.Close()
	}
}

// closeOnUnpair closes a removed device's websockets, after its copy tokens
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
	srv := &http.Server{Addr: addr, Handler: s, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: time.Minute, MaxHeaderBytes: 64 << 10}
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
