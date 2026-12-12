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
//   - meshFdPerStrangerBytes per source, and the host's total, per session;
//   - the idle floor: a stranger that takes fewer than meshFdStrangerFloorBytes
//     in a meshFdStrangerFloorWindow loses its connection (strangers.rs FLOOR,
//     attack review 2026-11-12 item 4), so idle websockets kept alive by
//     pings cannot hold the slots for the 30-minute lifetime.

import (
	"log"
	"net"
	"net/netip"
	"sync"
	"sync/atomic"
	"time"
)

// Vars so tests can shrink them.
var (
	meshFdStrangerSlots    = 16
	meshFdPerStrangerOpen  = 4
	meshFdStrangerRate     = float64(1 << 20)
	meshFdPerStrangerBytes = int64(256 << 20)

	meshFdStrangerFloorWindow = 60 * time.Second
	meshFdStrangerFloorBytes  = int64(16 << 10)
)

// meshFdStrangers is the door's state for one sharing session.
var meshFdStrangers = &fdStrangerDoor{}

type fdStrangerDoor struct {
	mu     sync.Mutex
	on     bool
	sess   uint64 // which sharing session; bumps on each open
	total  int64  // what all strangers may move this session; 0 = no total
	moved  int64  // bytes moved this session, both ways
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
//
// Unlike strangers.rs, where a total of 0 means "no total", there is no
// unbounded session here: 0 shuts the door. A host that wants no real cap
// (the Mac sharing for days) passes a very large number.
func setMeshFdStrangers(maxBytes int64) {
	d := meshFdStrangers
	d.mu.Lock()
	wasOn := d.on
	d.on = maxBytes > 0
	if d.on && !wasOn {
		d.sess++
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

// admit takes a slot for src in the current session, or reports false: door
// shut or full, no source address, src at its open or byte cap, or the session's total spent.
func (d *fdStrangerDoor) admit(src netip.Addr) (uint64, bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if !src.IsValid() || !d.on || d.open >= meshFdStrangerSlots || (d.total > 0 && d.moved >= d.total) {
		return 0, false
	}
	s := d.bySrc[src]
	if s == nil {
		s = &fdStrangerSrc{}
		d.bySrc[src] = s
	}
	if s.open >= meshFdPerStrangerOpen || s.moved >= meshFdPerStrangerBytes {
		return 0, false
	}
	s.open++
	d.open++
	return d.sess, true
}

// current: the door is open in session sess.
func (d *fdStrangerDoor) current(sess uint64) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.on && d.sess == sess
}

// release returns a slot. A connection from an earlier session holds no
// per-source count in this one's bySrc, so it only gives back the door slot.
func (d *fdStrangerDoor) release(src netip.Addr, sess uint64) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.open--
	if s := d.bySrc[src]; s != nil && sess == d.sess {
		s.open--
	}
}

// spend charges n bytes moved by src against the budgets and the shared rate.
// It returns how long to wait before moving them, and false when a budget is
// gone (the connection is then closed).
func (d *fdStrangerDoor) spend(src netip.Addr, sess uint64, n int) (time.Duration, bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.on || sess != d.sess {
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

// fdStrangerConn paces a stranger's connection, holds it to the idle floor,
// and returns its slot on close.
type fdStrangerConn struct {
	net.Conn
	src     netip.Addr
	door    *fdStrangerDoor
	sess    uint64
	once    sync.Once
	done    chan struct{}
	written atomic.Int64 // bytes written to the stranger, for the floor
}

// newFdStrangerConn wraps an admitted stranger's connection (session sess)
// and starts its floor watch.
func newFdStrangerConn(c net.Conn, src netip.Addr, door *fdStrangerDoor, sess uint64) *fdStrangerConn {
	sc := &fdStrangerConn{Conn: c, src: src, door: door, sess: sess, done: make(chan struct{})}
	go sc.floor(meshFdStrangerFloorWindow, meshFdStrangerFloorBytes)
	return sc
}

// floor closes the connection when a window passes with fewer than min bytes
// written to the stranger. Only bytes the stranger actually took count, so a
// stranger that stops reading (a write blocked on a zero window) is cut too:
// Close unblocks the write. Judged every quarter window, like strangers.rs.
func (c *fdStrangerConn) floor(window time.Duration, min int64) {
	tick := time.NewTicker(max(window/4, 10*time.Millisecond))
	defer tick.Stop()
	start, base := time.Now(), int64(0)
	for {
		select {
		case <-c.done:
			return
		case now := <-tick.C:
			if now.Sub(start) < window {
				continue
			}
			w := c.written.Load()
			if w-base < min {
				log.Printf("🛡️ fd port: stranger %s cut: %d bytes in %v", c.src, w-base, window)
				c.Close()
				return
			}
			start, base = now, w
		}
	}
}

func (c *fdStrangerConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 {
		w, ok := c.door.spend(c.src, c.sess, n)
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
		w, ok := c.door.spend(c.src, c.sess, end-done)
		if !ok {
			c.Close()
			return done, net.ErrClosed
		}
		c.door.wait(w)
		n, err := c.Conn.Write(p[done:end])
		done += n
		c.written.Add(int64(n))
		if err != nil {
			return done, err
		}
	}
	return done, nil
}

func (c *fdStrangerConn) Close() error {
	c.once.Do(func() {
		c.door.release(c.src, c.sess)
		if c.done != nil {
			close(c.done)
		}
	})
	return c.Conn.Close()
}
