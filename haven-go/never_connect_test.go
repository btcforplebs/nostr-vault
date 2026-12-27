package main

import (
	"context"
	"errors"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// testNeverConnect: an empty store and seed relays that all say "no list".
func testNeverConnect(t *testing.T) *neverConnectLists {
	t.Helper()
	db := newTestBackend(t, "outbox")
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	savedDB, saved := outboxDB, neverConnect
	t.Cleanup(func() {
		neverConnect.mu.Lock()
		looking := neverConnect.looking
		neverConnect.mu.Unlock()
		if looking != nil {
			<-looking
		}
		outboxDB, neverConnect = savedDB, saved
	})
	outboxDB = db
	neverConnect = newNeverConnectLists()
	neverConnect.seeds = func() []string { return nil }
	neverConnect.ask = func(context.Context, nostr.Filter) ([]*nostr.Event, bool, bool) { return nil, true, true }
	return neverConnect
}

// onLocalhost is url under another host name: the fakes all listen on 127.0.0.1.
func onLocalhost(url string) string { return strings.Replace(url, "127.0.0.1", "localhost", 1) }

func blockRelays(t *testing.T, sk string, at nostr.Timestamp, urls ...string) {
	t.Helper()
	ev := &nostr.Event{Kind: nostr.KindBlockedRelayList, CreatedAt: at}
	for _, u := range urls {
		ev.Tags = append(ev.Tags, nostr.Tag{"relay", u})
	}
	if err := ev.Sign(sk); err != nil {
		t.Fatal(err)
	}
	if err := outboxDB.ReplaceEvent(context.Background(), ev); err != nil {
		t.Fatal(err)
	}
	neverConnect.expire()
}

// expire makes the next read go to the store, as neverConnectTTL would.
func (n *neverConnectLists) expire() {
	n.mu.Lock()
	n.at = time.Time{}
	n.mu.Unlock()
}

func signFor(url string) error {
	ev := &nostr.Event{Kind: nostr.KindClientAuthentication, CreatedAt: nostr.Now(), Tags: nostr.Tags{{"relay", url}, {"challenge", "c"}}}
	err := signRelayAuth(context.Background(), url, ev)
	if (err == nil) != (ev.Sig != "") {
		return errors.New("signed and refused at once")
	}
	return err
}

func TestNeverConnectRelayGetsNoSignIn(t *testing.T) {
	const paid, normal = "wss://paid.example.com", "wss://normal.example.com"
	sk := signInSetup(t, paid, normal) // paid is a leftover Write entry
	other := nostr.GeneratePrivateKey()
	pk, _ := nostr.GetPublicKey(other)
	config.WhitelistedPubKeys = map[string]struct{}{config.OwnerPubKey: {}, pk: {}}
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	at := nostr.Now() - 100
	check := func(when string, want error) {
		t.Helper()
		if err := signFor(paid); !errors.Is(err, want) {
			t.Errorf("%s: %v, want %v", when, err, want)
		}
		if err := signFor(normal); err != nil {
			t.Errorf("%s: a normal relay got no sign-in: %v", when, err)
		}
	}
	check("on no list", nil)
	blockRelays(t, sk, at, paid+"/")
	check("blocked by the owner", errSignInNeverConnect)
	blockRelays(t, sk, at+1)
	check("unblocked", nil)
	blockRelays(t, other, at, "wss://PAID.example.com/inbox")
	check("blocked by another account", errSignInNeverConnect)
	blockRelays(t, other, at+1)
	check("unblocked by the other account", nil)
}

func TestNoSignInWhileNeverConnectIsUnknown(t *testing.T) {
	const paid = "wss://paid.example.com"
	sk := signInSetup(t, paid)
	setRelaySignInKey(sk)
	var asked atomic.Int32
	neverConnect.ask = func(context.Context, nostr.Filter) ([]*nostr.Event, bool, bool) {
		asked.Add(1)
		return nil, false, false
	}
	for range 3 {
		if err := signFor(paid); !errors.Is(err, errSignInNeverConnectUnknown) {
			t.Fatalf("no seed relay answered: %v", err)
		}
	}
	if n := asked.Load(); n != 1 {
		t.Errorf("asked the seed relays %d times in a row, want 1", n)
	}
	// A minute later they answer, and the list is only there.
	list := relayListOf(t, sk, nostr.KindBlockedRelayList, nostr.Tag{"relay", paid})
	neverConnect.failedAt = time.Time{}
	neverConnect.ask = func(context.Context, nostr.Filter) ([]*nostr.Event, bool, bool) {
		return []*nostr.Event{list}, true, false
	}
	if err := signFor(paid); !errors.Is(err, errSignInNeverConnect) {
		t.Errorf("the list came from a seed relay: %v", err)
	}
	if !neverConnect.blocks(paid) {
		t.Error("a list from a seed relay does not stop connections")
	}
	// The store can't be read.
	outboxDB = nil
	neverConnect.expire()
	if err := signFor("wss://paid2.example.com"); !errors.Is(err, errSignInNotOwnRelay) {
		t.Fatal(err)
	}
	config.BlastrRelays = append(config.BlastrRelays, "wss://paid2.example.com")
	if err := signFor("wss://paid2.example.com"); !errors.Is(err, errSignInNeverConnectUnknown) {
		t.Errorf("no store: %v", err)
	}
	if !neverConnect.blocks(paid) {
		t.Error("what was blocked is let through once the store can't be read")
	}
}

// The seed relay being asked for the list wants a sign-in itself.
func TestSeedSignInDoesNotWaitForItsOwnLookUp(t *testing.T) {
	r := newAuthRelay(t)
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	neverConnect.seeds = func() []string { return []string{r.url} }
	neverConnect.ask = func(ctx context.Context, f nostr.Filter) (found []*nostr.Event, answered, all bool) {
		n := fetchAnswered(ctx, []string{r.url}, f, func(nostr.RelayEvent) {})
		return nil, n > 0, n == 1
	}
	start := time.Now()
	if fetchAll(t, r.url, 1) != 0 || r.auths.Load() != 0 {
		t.Error("signed in before the list was known")
	}
	if took := time.Since(start); took > 2*time.Second {
		t.Errorf("held up for %v", took)
	}
}

// The first refused post waits for the lookup instead of being given up.
func TestFirstSignInWaitsForTheLookUp(t *testing.T) {
	r := newAuthRelay(t)
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	neverConnect.ask = func(context.Context, nostr.Filter) ([]*nostr.Event, bool, bool) {
		time.Sleep(200 * time.Millisecond)
		return nil, true, true
	}
	if res := blast(context.Background(), signInNote(t, sk)); res.accepted != 1 {
		t.Errorf("%+v, want it accepted", res)
	}
}

func TestNeverConnectOnTheWire(t *testing.T) {
	for _, reason := range []string{"auth-required: pay up", "ERROR: auth-required: pay up"} {
		t.Run(reason, func(t *testing.T) { neverConnectOnTheWire(t, reason) })
	}
}

func neverConnectOnTheWire(t *testing.T, reason string) {
	worded := func(a *authRelay) { a.reason = reason }
	blocked, normal := newAuthRelay(t, worded), newAuthRelay(t, worded)
	normalURL := onLocalhost(normal.url)
	normal.url = normalURL
	sk := signInSetup(t, blocked.url, normalURL)
	setRelaySignInKey(sk)
	saved := neverConnectLocal
	t.Cleanup(func() { neverConnectLocal = saved })
	neverConnectLocal = func(string) bool { return false }
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	pool = nostr.NewSimplePool(ctx, poolDialGate(), enginePoolRelayOptions())

	at := nostr.Now() - 100
	blockRelays(t, sk, at, blocked.url)
	q := openBlastQueue(t.TempDir() + "/q.json")
	note := signInNote(t, sk)
	blastOrKeep(ctx, q, note)
	if blocked.conns.Load() != 0 {
		t.Errorf("dialled a blocked relay %d times", blocked.conns.Load())
	}
	if normal.auths.Load() != 1 || normal.events.Load() != 2 || len(q.snapshot()) != 0 {
		t.Errorf("the other relay: %d sign-ins, %d sends, %d kept; want 1, 2, 0", normal.auths.Load(), normal.events.Load(), len(q.snapshot()))
	}
	if res := blast(ctx, signInNote(t, sk)); res.accepted != 1 || res.failed != 0 {
		t.Errorf("%+v: a blocked relay must not count as a failed one, that keeps a post queued", res)
	}
	if _, err := pool.EnsureRelay(blocked.url); err == nil || !relayHeld(blocked.url) {
		t.Errorf("the pool (%v) or negentropy (held %v) may dial it", err, relayHeld(blocked.url))
	}

	blockRelays(t, sk, at+1)
	if res := blast(ctx, signInNote(t, sk)); res.accepted != 2 || blocked.auths.Load() != 1 {
		t.Errorf("unblocked: %+v, %d sign-ins", res, blocked.auths.Load())
	}

	// Blocked while its socket is open: the engine pool closes it.
	rp := newRelayPoolGate(xsyncRelays{pool.Relays})
	rp.local = neverConnectLocal
	open, _ := pool.EnsureRelay(blocked.url)
	blockRelays(t, sk, at+2, blocked.url)
	rp.sweep()
	if open.IsConnected() || len(rp.openURLs()) != 1 {
		t.Errorf("still open: %v, sockets %v", open.IsConnected(), rp.openURLs())
	}
}

// Connecting follows the apps' RelayBlocklist.
func TestNeverConnectBlocksAsTheAppsDo(t *testing.T) {
	sk := signInSetup(t)
	blockRelays(t, sk, nostr.Now(), "wss://whole.example/", "wss://one.example/inbox", "ws://192.168.1.5:4869", "wss://box.fips", "not a relay")
	for url, want := range map[string]bool{
		"wss://whole.example": true, "wss://WHOLE.example./any": true, "wss://whole.example:8443": false,
		"wss://one.example/inbox/": true, "wss://one.example": false, "wss://one.example/outbox": false,
		"ws://192.168.1.5:4869": false, "ws://127.0.0.1:4869": false, "wss://box.fips": false, "wss://other.example": false, "": false,
	} {
		if got := neverConnect.blocks(url); got != want {
			t.Errorf("%q: %v, want %v", url, got, want)
		}
	}
	if got := neverConnect.without([]string{"wss://a.example", "wss://whole.example"}); !slices.Equal(got, []string{"wss://a.example"}) {
		t.Errorf("left with %v", got)
	}
}

func TestNoNeverConnectListIsKeptAcrossStarts(t *testing.T) {
	signInSetup(t)
	fs, owner := afero.NewMemMapFs(), config.OwnerPubKey
	neverConnect.open(fs, neverConnectFile)
	if _, ok := neverConnect.lookUp(context.Background(), []string{owner}); !ok {
		t.Fatal("lookup")
	}
	again := newNeverConnectLists()
	again.open(fs, neverConnectFile)
	if _, known := again.read(); !known || !again.hasNoList(owner) {
		t.Error("forgotten after a restart")
	}
	again.noList[owner] = time.Now().Add(-neverConnectNoList - time.Minute).Unix()
	again.expire()
	if _, known := again.read(); known {
		t.Error("believed for longer than a day")
	}
}
