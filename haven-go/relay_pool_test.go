package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// ─── R0 vectors: docs/relay-loading/vectors.json, `pool` ────────────────────

type poolVectorSocket struct {
	URL      string `json:"url"`
	Pinned   bool   `json:"pinned"`
	Busy     bool   `json:"busy"`
	LastUsed int64  `json:"last_used"`
}

type poolVectorGenerate struct {
	Count        int    `json:"count"`
	URL          string `json:"url"`
	Pad          int    `json:"pad"`
	PinnedFirst  int    `json:"pinned_first"`
	BusyFirst    int    `json:"busy_first"`
	LastUsedFrom int64  `json:"last_used_from"`
	LastUsedStep int64  `json:"last_used_step"`
}

type poolVector struct {
	Name       string          `json:"name"`
	Now        int64           `json:"now"`
	Open       json.RawMessage `json:"open"`
	Dial       string          `json:"dial"`
	DialPinned bool            `json:"dial_pinned"`
	Local      bool            `json:"local"`
	Sweep      bool            `json:"sweep"`
	Status     map[string]struct {
		State string `json:"state"`
		Until int64  `json:"until"`
	} `json:"status"`
	Want struct {
		Action string   `json:"action"`
		Close  []string `json:"close"`
	} `json:"want"`
}

func (v poolVector) sockets(t *testing.T) []poolVectorSocket {
	var list []poolVectorSocket
	if err := json.Unmarshal(v.Open, &list); err == nil {
		return list
	}
	var gen struct {
		Generate poolVectorGenerate `json:"generate"`
	}
	if err := json.Unmarshal(v.Open, &gen); err != nil {
		t.Fatalf("%s: open: %v", v.Name, err)
	}
	g := gen.Generate
	for n := range g.Count {
		list = append(list, poolVectorSocket{
			URL:      strings.ReplaceAll(g.URL, "{n}", fmt.Sprintf("%0*d", g.Pad, n)),
			Pinned:   n < g.PinnedFirst,
			Busy:     n < g.BusyFirst,
			LastUsed: g.LastUsedFrom + int64(n)*g.LastUsedStep,
		})
	}
	return list
}

func loadPoolVectors(t *testing.T) []poolVector {
	t.Helper()
	raw, err := os.ReadFile("../docs/relay-loading/vectors.json")
	if err != nil {
		t.Fatalf("R0 vectors: %v", err)
	}
	var file struct {
		Pool []poolVector `json:"pool"`
	}
	if err := json.Unmarshal(raw, &file); err != nil {
		t.Fatalf("R0 vectors: %v", err)
	}
	if len(file.Pool) == 0 {
		t.Fatal("R0 vectors: no pool cases")
	}
	return file.Pool
}

// fakePoolRelays stands in for SimplePool.Relays: *nostr.Relay values that
// are never dialled, with connected/busy kept beside them.
type fakePoolRelays struct {
	m      map[string]*nostr.Relay
	busy   map[*nostr.Relay]bool
	closed []string
}

func (f *fakePoolRelays) Range(fn func(string, *nostr.Relay) bool) {
	for _, k := range slices.Sorted(func(yield func(string) bool) {
		for k := range f.m {
			if !yield(k) {
				return
			}
		}
	}) {
		if !fn(k, f.m[k]) {
			return
		}
	}
}

func (f *fakePoolRelays) Load(u string) (*nostr.Relay, bool) { r, ok := f.m[u]; return r, ok }

func (f *fakePoolRelays) Compute(u string, fn func(*nostr.Relay, bool) (*nostr.Relay, bool)) (*nostr.Relay, bool) {
	old, ok := f.m[u]
	nv, del := fn(old, ok)
	if del {
		delete(f.m, u)
		return nil, false
	}
	f.m[u] = nv
	return nv, true
}

func newFakePool(now *time.Time) (*relayPool, *fakePoolRelays) {
	f := &fakePoolRelays{m: map[string]*nostr.Relay{}, busy: map[*nostr.Relay]bool{}}
	rp := newRelayPoolGate(f)
	rp.now = func() time.Time { return *now }
	rp.blocked = func(string) error { return nil }
	rp.ownRelays = func(context.Context) []string { return nil }
	rp.vaultURLs = func() []string { return nil }
	rp.connected = func(r *nostr.Relay) bool { return r != nil }
	rp.busy = func(r *nostr.Relay) bool { return f.busy[r] }
	rp.closeOne = func(r *nostr.Relay) { f.closed = append(f.closed, r.URL) }
	return rp, f
}

func TestRelayPoolVectors(t *testing.T) {
	for _, v := range loadPoolVectors(t) {
		t.Run(v.Name, func(t *testing.T) {
			now := time.UnixMilli(v.Now)
			rp, f := newFakePool(&now)
			for _, s := range v.sockets(t) {
				key := nostr.NormalizeURL(s.URL)
				r := &nostr.Relay{URL: key}
				f.m[key] = r
				f.busy[r] = s.Busy
				rp.lastUsed[key] = time.UnixMilli(s.LastUsed)
				if s.Pinned {
					k, ok := relaySignInPublicKey(key)
					if !ok {
						t.Fatalf("pinned %s has no list key", key)
					}
					rp.pinned[k] = true
				}
			}
			if v.DialPinned {
				k, ok := relaySignInPublicKey(nostr.NormalizeURL(v.Dial))
				if !ok {
					t.Fatalf("pinned dial %s has no list key", v.Dial)
				}
				rp.pinned[k] = true
			}
			rp.blocked = func(u string) error {
				st, ok := v.Status[nostr.NormalizeURL(u)]
				if ok && st.Until > now.UnixMilli() {
					return fmt.Errorf("%s: %s until %d", u, st.State, st.Until)
				}
				return nil
			}
			if v.Local != isPoolLocal(nostr.NormalizeURL(v.Dial)) && v.Dial != "" {
				t.Fatalf("local = %v for %s", !v.Local, v.Dial)
			}
			if v.Sweep {
				rp.sweep()
			} else {
				got, _ := rp.admit(v.Dial)
				if got != v.Want.Action {
					t.Fatalf("action = %q, want %q", got, v.Want.Action)
				}
			}
			want := v.Want.Close
			if want == nil {
				want = []string{}
			}
			got := f.closed
			if got == nil {
				got = []string{}
			}
			if !slices.Equal(got, want) {
				t.Fatalf("closed = %v, want %v", got, want)
			}
		})
	}
}

// ─── Engine-only rules beyond the vectors ───────────────────────────────────

func TestRelayPoolQueuedDialWakesWhenASocketFrees(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	rp, f := newFakePool(&now)
	rp.cap = 2
	for _, u := range []string{"wss://a.example", "wss://b.example"} {
		r := &nostr.Relay{URL: u}
		f.m[u], f.busy[r] = r, true
		rp.lastUsed[u] = now.Add(-time.Minute)
	}
	if got, _ := rp.admit("wss://c.example"); got != poolActionQueue {
		t.Fatalf("full and busy: %q, want queue", got)
	}
	// b's subscription ends; the next sweep sees it idle and the queued dial gets in.
	f.busy[f.m["wss://b.example"]] = false
	done := make(chan error, 1)
	go func() { done <- rp.gate("wss://c.example") }()
	now = now.Add(2 * time.Minute)
	rp.sweep()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("queued dial: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("queued dial never got a slot")
	}
	if !slices.Equal(f.closed, []string{"wss://b.example"}) {
		t.Fatalf("closed = %v", f.closed)
	}
}

func TestRelayPoolDialsInFlightTakeSlots(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	rp, _ := newFakePool(&now)
	rp.cap = 2
	for _, u := range []string{"wss://a.example", "wss://b.example"} {
		if got, _ := rp.admit(u); got != poolActionOpen {
			t.Fatalf("%s: %q", u, got)
		}
	}
	if got, _ := rp.admit("wss://c.example"); got != poolActionQueue {
		t.Fatalf("two dials in flight at cap 2: %q, want queue", got)
	}
	if got, _ := rp.admit("wss://a.example"); got != poolActionOpen {
		t.Fatalf("same URL again while dialling: %q, want open on its own slot", got)
	}
	rp.failed("wss://a.example", errors.New("dial tcp: i/o timeout"))
	t.Cleanup(func() { relayUnreachable.reached("wss://a.example") })
	if got, _ := rp.admit("wss://c.example"); got != poolActionOpen {
		t.Fatalf("after a failed dial freed its slot: %q", got)
	}
	now = now.Add(relayPoolDialReserve)
	if got, _ := rp.admit("wss://d.example"); got != poolActionOpen {
		t.Fatalf("stale reservations must expire: %q", got)
	}
}

func TestRelayPoolNeverEvictsARecentlyUsedSocket(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	rp, f := newFakePool(&now)
	rp.cap = 1
	r := &nostr.Relay{URL: "wss://a.example"}
	f.m["wss://a.example"] = r
	rp.lastUsed["wss://a.example"] = now.Add(-relayPoolEvictMinIdle + time.Second)
	if got, _ := rp.admit("wss://b.example"); got != poolActionQueue {
		t.Fatalf("socket used %s ago evicted: %q", relayPoolEvictMinIdle-time.Second, got)
	}
}

// Pinning is by the owner's lists and desktop vault URLs only: a query string
// pins nothing, and a .fips vault (no list key) is pinned by its URL
// (Tron, #3507 low 5).
func TestRelayPoolPinsVaultsByURLNotByQuery(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	rp, f := newFakePool(&now)
	const vault = "wss://abc123.fips/feed?token=x"
	rp.vaultURLs = func() []string { return []string{vault} }
	rp.refreshPinned(context.Background())
	rp.cap = 2
	for _, u := range []string{"wss://stranger.example/?token=y", nostr.NormalizeURL(vault)} {
		r := &nostr.Relay{URL: nostr.NormalizeURL(u)}
		f.m[r.URL] = r
		rp.lastUsed[r.URL] = now.Add(-time.Hour)
	}
	rp.mu.Lock()
	strangerPinned := rp.isPinnedLocked(nostr.NormalizeURL("wss://stranger.example/?token=y"))
	vaultPinned := rp.isPinnedLocked(nostr.NormalizeURL(vault))
	rp.mu.Unlock()
	if strangerPinned || !vaultPinned {
		t.Fatalf("pinned: stranger?query=%v vault=%v, want false/true", strangerPinned, vaultPinned)
	}
	if got, _ := rp.admit("wss://new.example"); got != poolActionOpen || !slices.Equal(f.closed, []string{nostr.NormalizeURL("wss://stranger.example/?token=y")}) {
		t.Fatalf("admit = %q closed %v, want the ?query stranger evicted", got, f.closed)
	}
}

func TestRelayPoolSweepStartsIdleWhenTheLastSubscriptionEnds(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	rp, f := newFakePool(&now)
	r := &nostr.Relay{URL: "wss://a.example"}
	f.m["wss://a.example"], f.busy[r] = r, true
	rp.lastUsed["wss://a.example"] = now.Add(-time.Hour)
	rp.sweep() // busy: idle clock restarts now
	f.busy[r] = false
	now = now.Add(relayPoolIdle)
	rp.sweep()
	if len(f.closed) != 0 {
		t.Fatalf("closed %v at exactly %s idle", f.closed, relayPoolIdle)
	}
	now = now.Add(time.Second)
	rp.sweep()
	if !slices.Equal(f.closed, []string{"wss://a.example"}) {
		t.Fatalf("closed = %v", f.closed)
	}
}

// TestEngineRelayPoolRealSockets runs the real SimplePool against local
// khatru relays, counted as public, at cap 2.
func TestEngineRelayPoolRealSockets(t *testing.T) {
	newRelay := func() string {
		srv := httptest.NewServer(khatru.NewRelay())
		t.Cleanup(srv.Close)
		return nostr.NormalizeURL("ws" + strings.TrimPrefix(srv.URL, "http"))
	}
	a, b, c := newRelay(), newRelay(), newRelay()
	t.Cleanup(func() {
		for _, u := range []string{a, b, c} {
			relayUnreachable.reached(u)
		}
	})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var rp *relayPool
	sp := nostr.NewSimplePool(ctx,
		nostr.WithDialGate(func(u string) error { return rp.gate(u) }, func(u string, err error) { rp.failed(u, err) }),
		nostr.WithDialSucceeded(func(u string) { rp.ok(u) }),
	)
	rp = newRelayPoolGate(xsyncRelays{sp.Relays})
	rp.ctx = ctx
	rp.cap = 2
	rp.ownRelays = func(context.Context) []string { return nil }
	rp.vaultURLs = func() []string { return nil }
	// The test relays live on 127.0.0.1; treat them as public here.
	rp.local = func(string) bool { return false }

	ra, err := sp.EnsureRelay(a)
	if err != nil {
		t.Fatal(err)
	}
	if again, err := sp.EnsureRelay(a); err != nil || again != ra {
		t.Fatalf("reuse: %v, same socket %v", err, again == ra)
	}
	if _, err := sp.EnsureRelay(b); err != nil {
		t.Fatal(err)
	}
	if got := rp.openURLs(); len(got) != 2 {
		t.Fatalf("open = %v", got)
	}
	// Both rested past the eviction floor: c takes a's place (least recently used).
	rp.mu.Lock()
	rp.lastUsed[a] = time.Now().Add(-2 * relayPoolEvictMinIdle)
	rp.lastUsed[b] = time.Now().Add(-relayPoolEvictMinIdle - time.Second)
	rp.mu.Unlock()
	if _, err := sp.EnsureRelay(c); err != nil {
		t.Fatal(err)
	}
	if got := rp.openURLs(); !slices.Equal(got, slices.Sorted(slices.Values([]string{b, c}))) {
		t.Fatalf("open after eviction = %v, want [%s %s]", got, b, c)
	}
	if ra.IsConnected() {
		t.Fatal("evicted socket still connected")
	}
}
