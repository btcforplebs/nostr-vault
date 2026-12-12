package main

// The FIPS Node path (RESEARCH plan §5 P3): with FIPS Node running, the
// owner's other devices reach this vault straight at this device's fd
// address, not through NV's engine on loopback. So haven-go listens on its
// own fd /128 and is itself the gate, by source address:
//
//   - a connection whose source is the fd address of a paired device's mesh
//     key (mesh_devices.go), or of a FIPS Node key bound to one
//     (meshBoundNodes, filled in by the binding store, P2), gets the relay;
//   - everyone else gets the capped mesh door while this device shares
//     (mesh_fd_strangers.go), and is closed before a byte is read otherwise.
//
// With FIPS Node's listen(port) (iOS and Android alike) any mesh node can
// reach this port, so this gate is what splits own devices from strangers,
// the way NV's engine does (fips-v2-android own_devices.rs).
//
// What the fd port serves a paired device is the own-device port: the relay in
// full, plain HTTP, marked meshOwnPortKey, so every own-port rule holds
// (the account key is refused for Blossom, writes are second-hand, blob
// reads are not the owner's app). The source fd address is the only
// identity the gate trusts; device tokens are still checked per request.

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"log"
	"net"
	"net/http"
	"net/netip"
	"sync"
)

// meshBoundNodes returns the FIPS Node keys bound to paired devices, as
// node key hex -> the mesh key hex it speaks for. P2 (binding storage) sets
// it; until then no node key is admitted. A binding counts only while its
// mesh key is still paired, so unpairing a device shuts its node out too.
var meshBoundNodes = func() map[string]string { return nil }

// fipsAddrOf: the fd address FIPS derives for an x-only key (hex): fd
// followed by the first 15 bytes of SHA-256(key), as upstream
// FipsAddress::from_node_addr (fips-apple docs/BRIDGE_CONTRACT.md).
func fipsAddrOf(keyHex string) (netip.Addr, bool) {
	raw, err := hex.DecodeString(keyHex)
	if err != nil || len(raw) != 32 {
		return netip.Addr{}, false
	}
	sum := sha256.Sum256(raw)
	var a [16]byte
	a[0] = 0xfd
	copy(a[1:], sum[:15])
	return netip.AddrFrom16(a), true
}

// meshFdAdmit: the paired mesh key (hex) a source address belongs to, or
// "" for a stranger.
func meshFdAdmit(src netip.Addr) string {
	src = src.Unmap().WithZone("")
	if !src.Is6() || src.As16()[0] != 0xfd {
		return ""
	}
	meshDevices.mu.RLock()
	paired := make([]string, 0, len(meshDevices.devices))
	for mesh := range meshDevices.devices {
		if meshDevices.self != "" && mesh != meshDevices.self {
			paired = append(paired, mesh)
		}
	}
	meshDevices.mu.RUnlock()
	for _, mesh := range paired {
		if a, ok := fipsAddrOf(mesh); ok && a == src {
			return mesh
		}
	}
	for node, mesh := range meshBoundNodes() {
		node, mesh = meshKeyHex(node), meshKeyHex(mesh)
		if node == "" || !meshDevices.paired(mesh) {
			continue
		}
		if a, ok := fipsAddrOf(node); ok && a == src {
			return mesh
		}
	}
	return ""
}

// meshFdListener admits paired sources, hands strangers to the door while it
// is open (paced, one slot each), and closes every other connection.
// The pairing is read per accept, so an unpair takes effect for the next
// connection (and the device's tokens are revoked at once anyway).
type meshFdListener struct {
	net.Listener
}

// meshFdConn is an admitted connection, its source, and the device it was
// admitted as ("" for a stranger at the door). Every open one is in
// meshFdOpen until it closes.
type meshFdConn struct {
	net.Conn
	src  netip.Addr
	mesh string
	once sync.Once
}

func (c *meshFdConn) Close() error {
	c.once.Do(func() {
		meshFdOpenMu.Lock()
		delete(meshFdOpen, c)
		meshFdOpenMu.Unlock()
	})
	return c.Conn.Close()
}

// stillAdmitted: the gate would still let this connection in now as a
// paired device. Always false for a stranger.
func (c *meshFdConn) stillAdmitted() bool {
	return c.mesh != "" && meshFdAdmit(c.src) == c.mesh
}

// meshFdOpen: the fd port's open connections, websockets included, so an
// unpair or a stop can cut them (a hijacked websocket never comes back
// through the handler, and Server.Close leaves it open).
var (
	meshFdOpenMu sync.Mutex
	meshFdOpen   = map[*meshFdConn]struct{}{}
)

// meshFdSweep closes every open paired-device fd connection the gate would
// now refuse. Strangers are untouched: they were never admitted as a device,
// and an unpaired device keeps no relay access by staying on. Runs after each
// change to the paired set; P2 calls it when bindings change.
func meshFdSweep() {
	meshFdCloseWhere(func(c *meshFdConn) bool { return c.mesh != "" && !c.stillAdmitted() })
}

func meshFdCloseWhere(drop func(*meshFdConn) bool) {
	meshFdOpenMu.Lock()
	var cut []*meshFdConn
	for c := range meshFdOpen {
		if drop(c) {
			cut = append(cut, c)
		}
	}
	meshFdOpenMu.Unlock()
	for _, c := range cut {
		c.Close()
	}
}

func (l meshFdListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		var src netip.Addr
		if ta, ok := c.RemoteAddr().(*net.TCPAddr); ok {
			src = ta.AddrPort().Addr()
		}
		var fc *meshFdConn
		if mesh := meshFdAdmit(src); mesh != "" {
			fc = &meshFdConn{Conn: c, src: src, mesh: mesh}
		} else if sess, ok := meshFdStrangers.admit(src); ok {
			fc = &meshFdConn{Conn: newFdStrangerConn(c, src, meshFdStrangers, sess), src: src}
		} else {
			log.Printf("🛡️ fd port: refused %s (not a paired device; door shut or full)", c.RemoteAddr())
			c.Close()
			continue
		}
		meshFdOpenMu.Lock()
		meshFdOpen[fc] = struct{}{}
		meshFdOpenMu.Unlock()
		// A stranger admitted just before the door shut (or reopened as a
		// new session) may have missed the shut's sweep: it was not in
		// meshFdOpen yet. The shut flips the door before it sweeps, so
		// checking after the add catches every such one.
		if sc, ok := fc.Conn.(*fdStrangerConn); ok && !sc.door.current(sc.sess) {
			fc.Close()
			continue
		}
		return fc, nil
	}
}

type meshFdPeerKey struct{}

// meshFdPeer: the paired mesh key (hex) a request was admitted as on the fd
// port, or "" for any other port.
func meshFdPeer(r *http.Request) string {
	if r == nil {
		return ""
	}
	c, _ := r.Context().Value(meshFdPeerKey{}).(*meshFdConn)
	if c == nil {
		return ""
	}
	return c.mesh
}

// meshFdConnContext tags each request with the device its connection was
// admitted as. A connection that did not come through meshFdListener gets
// no tag, so nothing downstream can mistake it for a gated one.
func meshFdConnContext(ctx context.Context, c net.Conn) context.Context {
	for {
		switch v := c.(type) {
		case *meshFdConn:
			return context.WithValue(ctx, meshFdPeerKey{}, v)
		case *trackedConn: // trackConns and the connection cap wrap the gate's conns
			c = v.Conn
			continue
		case *meshConn:
			c = v.Conn
			continue
		}
		return ctx
	}
}

// meshFdHandler serves a paired device the relay as the own-device port does,
// and a stranger the mesh door (meshHandler) while the door is open. It
// refuses anything not admitted by the gate, or no longer admitted: the pairing is
// checked again per request, so a keep-alive connection from a device that
// was unpaired since it connected is refused (Tron, #3495). Forwarding headers are dropped: the
// source address is the identity here, and khatru would otherwise take the
// client IP (its rate bucket) from X-Forwarded-For.
func meshFdHandler(inner http.Handler) http.Handler {
	own := markMeshOwnPort(inner)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, _ := r.Context().Value(meshFdPeerKey{}).(*meshFdConn)
		for _, h := range []string{"X-Forwarded-For", "X-Real-Ip", "X-Forwarded-Host", "X-Forwarded-Proto", "Forwarded"} {
			r.Header.Del(h)
		}
		if c != nil && c.mesh == "" {
			if !meshFdStrangers.isOn() {
				http.NotFound(w, r)
				return
			}
			meshHandler(w, r)
			return
		}
		if c == nil || !c.stillAdmitted() {
			http.NotFound(w, r)
			return
		}
		own.ServeHTTP(w, r)
	})
}

// meshFdWant is the host's last SetMeshFdListenC: the fd address and port to
// listen on, kept across relay restarts. A zero value means off.
var (
	meshFdMu   sync.Mutex
	meshFdWant netip.AddrPort
)

var errMeshFdAddr = errors.New("fd listen: not a FIPS address and port")

// setMeshFdListen opens (or, with an empty address, closes) the fd port on
// the live cycle. The host calls it when FIPS Node's status gives this
// device's fd address, and again with "" when FIPS Node stops.
func setMeshFdListen(addr string, port int) error {
	var want netip.AddrPort
	if addr != "" {
		a, err := netip.ParseAddr(addr)
		if err != nil || !a.Is6() || a.Zone() != "" || a.As16()[0] != 0xfd || port <= 0 || port > 65535 {
			return errMeshFdAddr
		}
		want = netip.AddrPortFrom(a, uint16(port))
	}
	meshFdMu.Lock()
	meshFdWant = want
	meshFdMu.Unlock()
	relayLC.mu.Lock()
	defer relayLC.mu.Unlock()
	c := relayLC.current.Load()
	if c == nil {
		return nil // the next start honours it
	}
	c.stopFdServer()
	c.startFdServer()
	return nil
}

// startFdServer listens on the wanted fd address, if any. Caller holds
// relayLC.mu or is inside startCycle's setup.
func (c *relayCycle) startFdServer() {
	meshFdMu.Lock()
	want := meshFdWant
	meshFdMu.Unlock()
	if c.fdServer != nil || c.server == nil || !want.IsValid() {
		return
	}
	addr := want.String()
	ln, err := net.Listen("tcp6", addr)
	if err != nil {
		log.Printf("🚫 fd port %s: %v", addr, err)
		return
	}
	srv := &http.Server{
		Addr:              addr,
		Handler:           meshFdHandler(c.server.Handler),
		ConnContext:       meshFdConnContext,
		ReadHeaderTimeout: meshReadHeaderTimeout,
		IdleTimeout:       meshIdleTimeout,
		MaxHeaderBytes:    64 << 10,
	}
	c.trackHijacked(srv)
	c.fdServer = srv
	c.spawn("mesh-fd-http-server", func() {
		if err := srv.Serve(c.trackConns(newMeshListener(meshFdListener{ln}))); err != nil && err != http.ErrServerClosed {
			log.Printf("🚫 fd HTTP server exited: %v", err)
		}
	})
	log.Printf("🔗 own devices listening at http://%s (strangers get the mesh door while sharing)", addr)
}

// stopFdServer closes the fd port.
func (c *relayCycle) stopFdServer() {
	if c.fdServer == nil {
		return
	}
	c.fdServer.Close()
	c.fdServer = nil
	// Close leaves hijacked websockets open; the old address is gone.
	meshFdCloseWhere(func(*meshFdConn) bool { return true })
	log.Println("🔗 fd port closed")
}

// closeOwnDeviceServers closes the own-device ports (loopback and fd) at a
// cycle's stop.
func (c *relayCycle) closeOwnDeviceServers() {
	if c.ownServer != nil {
		c.ownServer.Close()
	}
	c.stopFdServer()
}
