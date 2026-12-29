package main

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"sync"
	"time"

	"github.com/barrydeen/haven/pkg/runsafe"
	"github.com/nbd-wtf/go-nostr"
	"github.com/puzpuzpuz/xsync/v3"
)

// ─── Engine relay pool ──────────────────────────────────────────────────────
//
// One pool per relay cycle, shared by every job in it (feed sync, outbox
// cover, lookups, blast, WoT), with a cap on public sockets. The rules are
// the `pool` section of docs/relay-loading/vectors.json (R0):
//
//   - at most relayPoolCap public sockets open or being dialled at once.
//     Pinned sockets (the owner's own relays and desktop vaults) count toward
//     the cap but the pool never closes them, and a pinned dial never
//     queues: at the cap it closes an idle stranger if it can, else it goes
//     over the cap;
//   - local Vault sockets (loopback, LAN, .local) sit outside the cap;
//   - a dial to an open URL reuses that socket;
//   - at the cap, the least recently used socket that is idle (no
//     subscription) and not pinned is closed to make room. If every socket is
//     pinned or busy, the dial is queued until one frees up, for at most
//     relayPoolQueueWait; then it fails with errRelayPoolFull, which marks
//     nothing in the status book (the relay did nothing wrong);
//   - a sweep closes sockets that aren't pinned and have been idle more than
//     relayPoolIdle;
//   - every dial asks the status book first (relay_status_book.go): refused,
//     rate-limited or unreachable means skip. The pool tells the book how
//     each dial ended.
//
// go-nostr's SimplePool keeps doing the connecting; this type only gates its
// dials (WithDialGate / WithDialSucceeded) and closes sockets it no longer
// needs. The penalty box is left off: its check in EnsureRelay never fires
// (it only reads a nil map entry, and nothing stores one), and the status
// book's unreachable ladder is the backoff now.

const (
	relayPoolCap          = 30
	relayPoolIdle         = 60 * time.Second
	relayPoolSweepEvery   = 10 * time.Second
	relayPoolEvictMinIdle = 15 * time.Second // never close a socket used this recently: a publish may still wait for its OK
	relayPoolDialReserve  = 20 * time.Second // a dial holds its slot this long at most (EnsureRelay gives up at 15 s)
	relayPoolQueueWait    = 5 * time.Second  // a queued dial waits this long for a slot: short, since serial loops (blast retries, fetch_answered) pay it per relay before EnsureRelay's own 15 s
	relayPoolQueuePoll    = time.Second      // a queued dial re-checks this often (subscriptions end without telling us)
	relayPoolPinnedEvery  = 30 * time.Second // how often the owner's relay lists are re-read for pinning
)

var errRelayPoolFull = errors.New("relay pool full")

// Pool answers for one dial, as the vectors name them.
const (
	poolActionOpen  = "open"
	poolActionReuse = "reuse"
	poolActionSkip  = "skip"
	poolActionQueue = "queue"
)

// poolRelays is the part of SimplePool.Relays the pool reads.
type poolRelays interface {
	Range(func(url string, r *nostr.Relay) bool)
	Load(url string) (*nostr.Relay, bool)
	Compute(url string, fn func(old *nostr.Relay, loaded bool) (*nostr.Relay, bool)) (*nostr.Relay, bool)
}

type relayPool struct {
	mu       sync.Mutex
	relays   poolRelays
	cap      int
	idle     time.Duration
	now      func() time.Time
	lastUsed map[string]time.Time // normalized URL → last dial-gate pass or busy sweep
	dialing  map[string]time.Time // normalized URL → when its dial took a slot
	pinned   map[string]bool      // relaySignInPublicKey keys of the owner's own relays
	pinnedAt map[string]bool      // normalized desktop vault URLs (a .fips one has no list key)

	changed chan struct{} // closed and replaced whenever a slot may have freed

	local     func(url string) bool              // a local Vault socket (isPoolLocal)
	blocked   func(url string) error             // the status book's answer
	ownRelays func(ctx context.Context) []string // the owner's relays, as list keys
	vaultURLs func() []string                    // the owner's desktop vaults
	ctx       context.Context                    // queued dials give up when it ends
	connected func(r *nostr.Relay) bool
	busy      func(r *nostr.Relay) bool
	closeOne  func(r *nostr.Relay)
}

func newRelayPoolGate(relays poolRelays) *relayPool {
	return &relayPool{
		relays:    relays,
		cap:       relayPoolCap,
		idle:      relayPoolIdle,
		now:       time.Now,
		lastUsed:  map[string]time.Time{},
		dialing:   map[string]time.Time{},
		pinned:    map[string]bool{},
		pinnedAt:  map[string]bool{},
		changed:   make(chan struct{}),
		ctx:       context.Background(),
		local:     isPoolLocal,
		blocked:   relayStatuses.blocked,
		ownRelays: pinnedOwnRelays,
		vaultURLs: func() []string { return config.DesktopVaultURLs },
		connected: func(r *nostr.Relay) bool { return r != nil && r.IsConnected() },
		busy:      func(r *nostr.Relay) bool { return r != nil && r.Subscriptions.Size() > 0 },
		closeOne:  func(r *nostr.Relay) { _ = r.Close() },
	}
}

// newEngineRelayPool builds the relay cycle's pool: capped, idle-closing,
// gated by the status book. The sweeper stops with ctx.
func newEngineRelayPool(ctx context.Context) *nostr.SimplePool {
	var rp *relayPool
	sp := nostr.NewSimplePool(ctx,
		nostr.WithDialGate(func(url string) error { return rp.gate(url) },
			func(url string, err error) { rp.failed(url, err) }),
		nostr.WithDialSucceeded(func(url string) { rp.ok(url) }),
		enginePoolRelayOptions(),
	)
	rp = newRelayPoolGate(xsyncRelays{sp.Relays})
	rp.ctx = ctx
	runsafe.Go("relayPool.sweep", func() { rp.run(ctx) })
	return sp
}

// xsyncRelays adapts SimplePool.Relays to poolRelays.
type xsyncRelays struct {
	m *xsync.MapOf[string, *nostr.Relay]
}

func (x xsyncRelays) Range(f func(string, *nostr.Relay) bool) { x.m.Range(f) }
func (x xsyncRelays) Load(u string) (*nostr.Relay, bool)      { return x.m.Load(u) }
func (x xsyncRelays) Compute(u string, fn func(*nostr.Relay, bool) (*nostr.Relay, bool)) (*nostr.Relay, bool) {
	return x.m.Compute(u, fn)
}

// isLocal: a local Vault socket (loopback, LAN, .local). Outside the cap,
// never closed by the pool.
func isPoolLocal(url string) bool { return isLocalRelayURL(url) }

// isPinnedLocked: counts toward the cap, never closed by the pool. Caller
// holds mu.
func (rp *relayPool) isPinnedLocked(url string) bool {
	if rp.pinnedAt[url] {
		return true
	}
	k, ok := relaySignInPublicKey(url)
	return ok && rp.pinned[k]
}

// gate runs before every EnsureRelay, for a reuse as well as a new dial. A
// dial with no room waits (queues) up to relayPoolQueueWait. A pinned dial
// never queues (admit).
func (rp *relayPool) gate(rawURL string) error {
	deadline := time.NewTimer(relayPoolQueueWait)
	defer deadline.Stop()
	for {
		action, wake := rp.admit(rawURL)
		switch action {
		case poolActionSkip:
			return rp.blocked(rawURL) // the book's own reason
		case poolActionOpen, poolActionReuse:
			return nil
		}
		poll := time.NewTimer(relayPoolQueuePoll)
		select {
		case <-wake:
		case <-poll.C:
		case <-deadline.C:
			poll.Stop()
			return fmt.Errorf("%w (%d sockets pinned or busy): %s", errRelayPoolFull, rp.cap, nostr.NormalizeURL(rawURL))
		case <-rp.ctx.Done():
			poll.Stop()
			return context.Cause(rp.ctx)
		}
		poll.Stop()
	}
}

// admit decides one dial: open (a slot is taken; an idle socket may have
// been closed for it), reuse, skip (status book) or queue. wake is closed
// when a slot may have freed.
func (rp *relayPool) admit(rawURL string) (action string, wake <-chan struct{}) {
	if rp.blocked(rawURL) != nil {
		return poolActionSkip, nil
	}
	url := nostr.NormalizeURL(rawURL)
	rp.mu.Lock()
	defer rp.mu.Unlock()
	now := rp.now()
	if r, ok := rp.relays.Load(url); ok && rp.connected(r) {
		rp.lastUsed[url] = now
		return poolActionReuse, nil
	}
	if rp.local(url) {
		return poolActionOpen, nil
	}
	if at, ok := rp.dialing[url]; ok && now.Sub(at) < relayPoolDialReserve {
		rp.lastUsed[url] = now
		return poolActionOpen, nil // EnsureRelay serializes dials per URL; this one reuses the slot
	}
	// The owner's own relays and vaults never wait behind strangers: at the
	// cap a pinned dial still closes an idle socket if it can, and goes over
	// the cap if it can't (there are a handful of them at most).
	if rp.openLocked(now) >= rp.cap && !rp.evictLocked(now) && !rp.isPinnedLocked(url) {
		return poolActionQueue, rp.changed
	}
	rp.lastUsed[url] = now
	rp.dialing[url] = now
	return poolActionOpen, nil
}

func (rp *relayPool) failed(url string, err error) {
	relayStatuses.dialFailed(url, err)
	rp.mu.Lock()
	delete(rp.dialing, nostr.NormalizeURL(url))
	rp.wakeLocked()
	rp.mu.Unlock()
}

func (rp *relayPool) ok(url string) {
	relayStatuses.dialOK(url)
	rp.mu.Lock()
	delete(rp.dialing, nostr.NormalizeURL(url))
	rp.mu.Unlock()
}

// wakeLocked tells queued dials a slot may have freed.
func (rp *relayPool) wakeLocked() {
	close(rp.changed)
	rp.changed = make(chan struct{})
}

// openLocked counts public relays open or being dialled.
func (rp *relayPool) openLocked(now time.Time) int {
	n := 0
	rp.relays.Range(func(url string, r *nostr.Relay) bool {
		if rp.connected(r) && !rp.local(url) {
			n++
		}
		return true
	})
	for url, at := range rp.dialing {
		if now.Sub(at) >= relayPoolDialReserve {
			delete(rp.dialing, url)
			continue
		}
		if r, ok := rp.relays.Load(url); !ok || !rp.connected(r) {
			n++
		}
	}
	return n
}

// evictLocked closes the least recently used public relay with no
// subscription that has rested relayPoolEvictMinIdle. False if none can go.
func (rp *relayPool) evictLocked(now time.Time) bool {
	victim, oldest := "", now
	rp.relays.Range(func(url string, r *nostr.Relay) bool {
		if !rp.connected(r) || rp.local(url) || rp.isPinnedLocked(url) || rp.busy(r) {
			return true
		}
		used := rp.lastUsed[url]
		if now.Sub(used) >= relayPoolEvictMinIdle && used.Before(oldest) {
			victim, oldest = url, used
		}
		return true
	})
	if victim == "" {
		return false
	}
	rp.dropLocked(victim)
	return true
}

// dropLocked takes url out of the pool and closes it.
func (rp *relayPool) dropLocked(url string) {
	var gone *nostr.Relay
	rp.relays.Compute(url, func(old *nostr.Relay, loaded bool) (*nostr.Relay, bool) {
		gone = old
		return nil, true // delete
	})
	delete(rp.lastUsed, url)
	rp.wakeLocked()
	if gone != nil {
		rp.closeOne(gone)
	}
}

// sweep closes public relays idle for rp.idle and forgets stale bookkeeping.
func (rp *relayPool) sweep() {
	for _, url := range rp.openURLs() {
		if neverConnect.blocks(url) { // blocked since it was opened
			rp.mu.Lock()
			rp.dropLocked(url)
			rp.mu.Unlock()
		}
	}
	rp.mu.Lock()
	defer rp.mu.Unlock()
	now := rp.now()
	var idle []string
	rp.relays.Range(func(url string, r *nostr.Relay) bool {
		switch {
		case !rp.connected(r) || rp.local(url) || rp.isPinnedLocked(url):
		case rp.busy(r):
			rp.lastUsed[url] = now // idle counts from when its last subscription ended
		default:
			if used, ok := rp.lastUsed[url]; !ok {
				rp.lastUsed[url] = now // opened before the gate saw it
			} else if now.Sub(used) > rp.idle {
				idle = append(idle, url)
			}
		}
		return true
	})
	for _, url := range idle {
		rp.dropLocked(url)
	}
	for url, used := range rp.lastUsed {
		if _, open := rp.relays.Load(url); !open && now.Sub(used) >= 2*rp.idle {
			delete(rp.lastUsed, url)
		}
	}
	for url, at := range rp.dialing {
		if now.Sub(at) >= relayPoolDialReserve {
			delete(rp.dialing, url)
		}
	}
	rp.wakeLocked() // a dropped socket or an ended subscription may make room
}

// pinnedOwnRelays: the owner's relay lists and desktop vaults, as list keys.
// A .fips vault has no list key; refreshPinned pins it by its URL.
func pinnedOwnRelays(ctx context.Context) []string {
	keys := ownSignInRelays(ctx)
	for _, v := range config.DesktopVaultURLs {
		if k, ok := relaySignInPublicKey(v); ok {
			keys = append(keys, k)
		}
	}
	return keys
}

// refreshPinned re-reads the owner's relay lists (outside mu: it reads the DB).
func (rp *relayPool) refreshPinned(ctx context.Context) {
	keys := rp.ownRelays(ctx)
	set := make(map[string]bool, len(keys))
	for _, k := range keys {
		set[k] = true
	}
	vaults := rp.vaultURLs()
	at := make(map[string]bool, len(vaults))
	for _, v := range vaults {
		at[nostr.NormalizeURL(v)] = true
	}
	rp.mu.Lock()
	rp.pinned = set
	rp.pinnedAt = at
	rp.mu.Unlock()
}

func (rp *relayPool) run(ctx context.Context) {
	sweep := time.NewTicker(relayPoolSweepEvery)
	defer sweep.Stop()
	lastPinned := time.Time{}
	for {
		if time.Since(lastPinned) >= relayPoolPinnedEvery {
			runsafe.Run("relayPool.pinned", func() { rp.refreshPinned(ctx) })
			lastPinned = time.Now()
		}
		select {
		case <-ctx.Done():
			return
		case <-sweep.C:
			rp.sweep()
		}
	}
}

// openURLs lists the public sockets open now, local ones left out.
func (rp *relayPool) openURLs() []string {
	rp.mu.Lock()
	defer rp.mu.Unlock()
	var out []string
	rp.relays.Range(func(url string, r *nostr.Relay) bool {
		if rp.connected(r) && !rp.local(url) {
			out = append(out, url)
		}
		return true
	})
	slices.Sort(out)
	return out
}
