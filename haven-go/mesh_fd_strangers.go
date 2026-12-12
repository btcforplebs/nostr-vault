package main

// Strangers on the fd port (RESEARCH/NV_V35_DEVICES_DASHBOARD_FLOW §5.4 PR 1,
// Logen 2026-12-12: "anyone can read, but only over the mesh, and only if
// the mobile vault is on"). With FIPS Node's `listen`, any mesh node can reach
// this device's fd port. A paired device still gets the relay in full
// (mesh_fd_listener.go); everyone else gets the same capped mesh door NV's own
// engine gives strangers (mesh_door.go via fips-v2-android strangers.rs):
// outbox reads with the mesh caps, public blobs, gift wraps into /inbox, and
// writes only the owner signed. Never /copy/v2, /chat or /private.
//
// The door is shut until the host opens it (SetMeshFdStrangersC), and the
// host opens it only while this phone shares (kiosk or share while open).
// While it is shut a stranger is closed at accept, as before.
//
// The caps match strangers.rs, since its Rust door does not sit on this path:
//   - meshFdStrangerSlots connections at once, the next one closed;
//   - meshFdPerStrangerOpen at once from one source address;
//   - meshFdStrangerRate bytes/s for all strangers together, both ways;
//   - meshFdPerStrangerBytes per source, and the host's total, per session.

import (
	"net"
	"net/netip"
	"sync"
	"time"
)

// Vars so tests can shrink them.
var (
	meshFdStrangerSlots    = 16
	meshFdPerStrangerOpen  = 4
	meshFdStrangerRate     = float64(1 << 20)
	meshFdPerStrangerBytes = int64(256 << 20)
)

// meshFdStrangers is the door's state for one sharing session.
var meshFdStrangers = &fdStrangerDoor{}

type fdStrangerDoor struct {
	mu     sync.Mutex
	on     bool
	total  int64 // what all strangers may move this session; 0 = no total
	moved  int64 // bytes moved this session, both ways
	open   int
	bySrc  map[netip.Addr]*fdStrangerSrc
	tokens float64 // rate bucket, bytes
	last   time.Time
	now    func() time.Time
	sleep  func(time.Duration)
}

type fdStrangerSrc struct {
	open  int
	moved int64
}

// setMeshFdStrangers opens the door with a total byte budget for the session
// (maxBytes > 0), or shuts it (maxBytes <= 0) and cuts every stranger's
// connection. Opening again starts a new session: counters back to zero.
func setMeshFdStrangers(maxBytes int64) {
	d := meshFdStrangers
	d.mu.Lock()
	wasOn := d.on
	d.on = maxBytes > 0
	if d.on && !wasOn {
		d.total, d.moved = maxBytes, 0
		d.bySrc = map[netip.Addr]*fdStrangerSrc{}
		d.tokens, d.last = meshFdStrangerRate, time.Time{}
	} else if d.on {
		d.total = maxBytes
	}
	d.mu.Unlock()
	if !d.on {
		meshFdCloseWhere(func(c *meshFdConn) bool { return c.mesh == "" })
	}
}

// meshFdStrangersMoved: bytes strangers moved this session, so the host can
// charge its daily budget.
func meshFdStrangersMoved() int64 {
	d := meshFdStrangers
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.moved
}

func (d *fdStrangerDoor) isOn() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.on
}

// admit takes a slot for src, or reports false: door shut or full, src at its
// open or byte cap, or the session's total spent.
func (d *fdStrangerDoor) admit(src netip.Addr) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.on || d.open >= meshFdStrangerSlots || (d.total > 0 && d.moved >= d.total) {
		return false
	}
	s := d.bySrc[src]
	if s == nil {
		s = &fdStrangerSrc{}
		d.bySrc[src] = s
	}
	if s.open >= meshFdPerStrangerOpen || s.moved >= meshFdPerStrangerBytes {
		return false
	}
	s.open++
	d.open++
	return true
}

func (d *fdStrangerDoor) release(src netip.Addr) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.open--
	if s := d.bySrc[src]; s != nil {
		s.open--
	}
}

// spend charges n bytes moved by src against the budgets and the shared rate.
// It returns how long to wait before moving them, and false when a budget is
// gone (the connection is then closed).
func (d *fdStrangerDoor) spend(src netip.Addr, n int) (time.Duration, bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.on {
		return 0, false
	}
	s := d.bySrc[src]
	if s == nil {
		return 0, false
	}
	if s.moved >= meshFdPerStrangerBytes || (d.total > 0 && d.moved >= d.total) {
		return 0, false
	}
	s.moved += int64(n)
	d.moved += int64(n)
	now := d.clock()
	if !d.last.IsZero() {
		d.tokens += now.Sub(d.last).Seconds() * meshFdStrangerRate
		if d.tokens > meshFdStrangerRate {
			d.tokens = meshFdStrangerRate // at most one second's burst
		}
	}
	d.last = now
	d.tokens -= float64(n)
	if d.tokens >= 0 {
		return 0, true
	}
	return time.Duration(-d.tokens / meshFdStrangerRate * float64(time.Second)), true
}

func (d *fdStrangerDoor) clock() time.Time {
	if d.now != nil {
		return d.now()
	}
	return time.Now()
}

func (d *fdStrangerDoor) wait(w time.Duration) {
	if w <= 0 {
		return
	}
	if d.sleep != nil {
		d.sleep(w)
		return
	}
	time.Sleep(w)
}

// meshFdStrangerChunk: the most a stranger's write moves before it is charged
// again, so one big write cannot run ahead of the rate.
const meshFdStrangerChunk = 32 << 10

// fdStrangerConn paces a stranger's connection and returns its slot on close.
type fdStrangerConn struct {
	net.Conn
	src  netip.Addr
	door *fdStrangerDoor
	once sync.Once
}

func (c *fdStrangerConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 {
		w, ok := c.door.spend(c.src, n)
		if !ok {
			c.Close()
			return n, net.ErrClosed
		}
		c.door.wait(w)
	}
	return n, err
}

func (c *fdStrangerConn) Write(p []byte) (int, error) {
	done := 0
	for done < len(p) {
		end := min(len(p), done+meshFdStrangerChunk)
		w, ok := c.door.spend(c.src, end-done)
		if !ok {
			c.Close()
			return done, net.ErrClosed
		}
		c.door.wait(w)
		n, err := c.Conn.Write(p[done:end])
		done += n
		if err != nil {
			return done, err
		}
	}
	return done, nil
}

func (c *fdStrangerConn) Close() error {
	c.once.Do(func() { c.door.release(c.src) })
	return c.Conn.Close()
}
