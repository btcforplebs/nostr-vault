package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/nbd-wtf/go-nostr"
)

// authRelay is a fake paid relay: it sends AUTH on connect and refuses every
// REQ (CLOSED) and EVENT (OK false) with auth-required until a valid 22242
// for its challenge and URL arrives on that connection.
type authRelay struct {
	url          string
	conns        atomic.Int32
	auths        atomic.Int32
	reqs         atomic.Int32
	events       atomic.Int32
	refuseAuth   bool // answer the AUTH with OK false
	refuseAlways bool // keep refusing REQs after the AUTH's OK
	reason       string
	mu           sync.Mutex
	signers      []string
}

func newAuthRelay(t *testing.T, opts ...func(*authRelay)) *authRelay {
	a := &authRelay{reason: "auth-required: pay up"}
	for _, o := range opts {
		o(a)
	}
	up := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer c.Close()
		a.conns.Add(1)
		challenge := nostr.GeneratePrivateKey()[:16]
		var wmu sync.Mutex
		send := func(s string) { wmu.Lock(); c.WriteMessage(websocket.TextMessage, []byte(s)); wmu.Unlock() }
		send(`["AUTH","` + challenge + `"]`)
		authed := false
		for {
			_, msg, err := c.ReadMessage()
			if err != nil {
				return
			}
			var frame []json.RawMessage
			if json.Unmarshal(msg, &frame) != nil || len(frame) < 2 {
				continue
			}
			var typ string
			json.Unmarshal(frame[0], &typ)
			switch typ {
			case "REQ":
				var id string
				json.Unmarshal(frame[1], &id)
				a.reqs.Add(1)
				if !authed || a.refuseAlways {
					send(`["CLOSED","` + id + `","` + a.reason + `"]`)
				} else {
					send(`["EOSE","` + id + `"]`)
				}
			case "EVENT":
				var ev nostr.Event
				json.Unmarshal(frame[1], &ev)
				a.events.Add(1)
				if !authed {
					send(`["OK","` + ev.ID + `",false,"` + a.reason + `"]`)
				} else {
					send(`["OK","` + ev.ID + `",true,""]`)
				}
			case "AUTH":
				var ev nostr.Event
				json.Unmarshal(frame[1], &ev)
				a.auths.Add(1)
				ok, _ := ev.CheckSignature()
				valid := ok && ev.Kind == 22242 && ev.Tags.Find("challenge")[1] == challenge &&
					strings.TrimSuffix(ev.Tags.Find("relay")[1], "/") == strings.TrimSuffix(a.url, "/")
				a.mu.Lock()
				a.signers = append(a.signers, ev.PubKey)
				a.mu.Unlock()
				if valid && !a.refuseAuth {
					authed = true
					send(`["OK","` + ev.ID + `",true,""]`)
				} else {
					send(`["OK","` + ev.ID + `",false,"restricted: not a member"]`)
				}
			}
		}
	}))
	t.Cleanup(srv.Close)
	a.url = nostr.NormalizeURL("ws" + strings.TrimPrefix(srv.URL, "http"))
	return a
}

// signInSetup: an owner with ownLists as their Write list, the fake relays
// counted as public (they listen on ws://127.0.0.1), a fresh status book and
// pool. Returns the owner's key.
func signInSetup(t *testing.T, ownLists ...string) (sk string) {
	t.Helper()
	savedCfg, savedPool, savedKey, savedPub, savedDB := config, pool, relaySignInKey.Load(), relaySignInPublicKey, outboxDB
	t.Cleanup(func() {
		config, pool, outboxDB, relaySignInPublicKey = savedCfg, savedPool, savedDB, savedPub
		relaySignInKey.Store(savedKey)
		resetLiveRelayLists()
		forgetOwnerRelayLists()
		relaySignIns.reset()
	})
	sk = nostr.GeneratePrivateKey()
	config.OwnerPubKey, _ = nostr.GetPublicKey(sk)
	config.BlastrRelays = ownLists
	config.BlastrFromOwnerList = false
	config.DmRelays = nil
	config.DesktopVaultURLs = nil
	config.BlastrTimeoutSeconds = 5
	outboxDB = nil
	resetLiveRelayLists()
	forgetOwnerRelayLists()
	relaySignIns.reset()
	relaySignInKey.Store(nil)
	relaySignInPublicKey = func(raw string) (string, bool) {
		return strings.TrimSuffix(nostr.NormalizeURL(raw), "/"), raw != ""
	}
	config.WhitelistedPubKeys = map[string]struct{}{config.OwnerPubKey: {}}
	testNeverConnect(t)
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	pool = nostr.NewSimplePool(ctx, enginePoolRelayOptions())
	return sk
}

// fetchAll runs n REQs on one connection at once and reports how many got
// their EOSE (served), as the import and catch-up read through the pool.
func fetchAll(t *testing.T, url string, n int) int {
	t.Helper()
	relay, err := pool.EnsureRelay(url)
	if err != nil {
		t.Fatal(err)
	}
	var served atomic.Int32
	var wg sync.WaitGroup
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			defer cancel()
			sub, err := relay.Subscribe(ctx, nostr.Filters{{Kinds: []int{1}, Limit: 1}})
			if err != nil {
				return
			}
			select {
			case <-sub.EndOfStoredEvents:
				served.Add(1)
			case <-sub.ClosedReason:
			case <-ctx.Done():
			}
		}()
	}
	wg.Wait()
	return int(served.Load())
}

func signInNote(t *testing.T, sk string) *nostr.Event {
	ev := &nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "hello"}
	if err := ev.Sign(sk); err != nil {
		t.Fatal(err)
	}
	return ev
}

// Own relay, owner key here: one AUTH per connection, signed by the owner,
// shared by three REQs at once, and every refused REQ is sent again and served.
func TestEngineSignsInOnceAndResendsReqs(t *testing.T) {
	r := newAuthRelay(t)
	sk := signInSetup(t, r.url)
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	if got := fetchAll(t, r.url, 3); got != 3 {
		t.Fatalf("served %d of 3 REQs", got)
	}
	if r.auths.Load() != 1 {
		t.Fatalf("AUTHs = %d, want 1 per connection", r.auths.Load())
	}
	// A REQ that arrives after the OK is served at once, so 3 to 6 REQs:
	// never more than twice each.
	if n := r.reqs.Load(); n < 3 || n > 6 {
		t.Fatalf("REQs = %d, want 3-6 (each sent at most twice)", n)
	}
	if r.signers[0] != config.OwnerPubKey {
		t.Fatalf("AUTH signed by %.8s, want the owner", r.signers[0])
	}
	if st := relaySignIns.state(strings.TrimSuffix(r.url, "/")); st.State != relaySignInOK {
		t.Fatalf("status %q, want signed-in", st.State)
	}
	// Later REQs on the signed-in connection: no new AUTH.
	fetchAll(t, r.url, 2)
	if r.auths.Load() != 1 {
		t.Fatalf("AUTHs = %d after more REQs", r.auths.Load())
	}
}

// The blastr copy of a post: refused, one AUTH, sent once more, accepted.
func TestBlastSignsInAndResendsEvent(t *testing.T) {
	r := newAuthRelay(t)
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	res := blast(context.Background(), signInNote(t, sk))
	if res.accepted != 1 || r.auths.Load() != 1 || r.events.Load() != 2 {
		t.Fatalf("accepted %d, AUTHs %d, EVENTs %d; want 1, 1, 2", res.accepted, r.auths.Load(), r.events.Load())
	}
}

// Bunker / read-only / box: no key here. Nothing is signed, the relay is
// marked needs-sign-in, the post is not called refused and is not re-sent
// three times in a row.
func TestNoKeyMarksNeedsSignInNeverSigns(t *testing.T) {
	r := newAuthRelay(t)
	sk := signInSetup(t, r.url)
	setRelaySignInKey("")
	if got := fetchAll(t, r.url, 2); got != 0 {
		t.Fatalf("served %d without a sign-in", got)
	}
	res := blast(context.Background(), signInNote(t, sk))
	if r.auths.Load() != 0 {
		t.Fatalf("AUTHs = %d with no key", r.auths.Load())
	}
	if res.rejected != 0 || res.failed != 1 {
		t.Fatalf("blast %+v: want failed (kept for later), not rejected", res)
	}
	if r.events.Load() != 1 {
		t.Fatalf("EVENTs = %d, want 1 (no back-to-back retries)", r.events.Load())
	}
	if st := relaySignIns.state(strings.TrimSuffix(r.url, "/")); st.State != relaySignInNeeded {
		t.Fatalf("status %q, want needs-sign-in", st.State)
	}
}

// A relay outside the owner's lists (a look-up or import seed) is never
// signed in to, even with the key here.
func TestOtherRelaysNeverSignedIn(t *testing.T) {
	own := newAuthRelay(t)
	other := newAuthRelay(t)
	sk := signInSetup(t, own.url)
	setRelaySignInKey(sk)
	if got := fetchAll(t, other.url, 2); got != 0 {
		t.Fatalf("served %d", got)
	}
	if other.auths.Load() != 0 {
		t.Fatalf("AUTHs to a relay not in the owner's lists: %d", other.auths.Load())
	}
}

// A key that isn't the owner's (another account, a device or mesh key) is
// never used.
func TestNonOwnerKeyNeverSigns(t *testing.T) {
	r := newAuthRelay(t)
	signInSetup(t, r.url)
	setRelaySignInKey(nostr.GeneratePrivateKey())
	fetchAll(t, r.url, 1)
	if r.auths.Load() != 0 {
		t.Fatalf("AUTHs with a non-owner key: %d", r.auths.Load())
	}
	if st := relaySignIns.state(strings.TrimSuffix(r.url, "/")); st.State != relaySignInNeeded {
		t.Fatalf("status %q, want needs-sign-in", st.State)
	}
}

// A relay that refuses the AUTH: asked once, then not again this run, even on
// a new connection. Handing the key over again lets it be asked once more.
func TestRefusedAuthGivesUpForTheRun(t *testing.T) {
	r := newAuthRelay(t, func(a *authRelay) { a.refuseAuth = true })
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	fetchAll(t, r.url, 3)
	if r.auths.Load() != 1 {
		t.Fatalf("AUTHs = %d, want 1", r.auths.Load())
	}
	st := relaySignIns.state(strings.TrimSuffix(r.url, "/"))
	if st.State != relaySignInRefused || !strings.Contains(st.Reason, "not a member") {
		t.Fatalf("status %+v, want refused with the relay's words", st)
	}
	// A fresh connection (new pool): still no second AUTH.
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	pool = nostr.NewSimplePool(ctx, enginePoolRelayOptions())
	fetchAll(t, r.url, 1)
	if r.conns.Load() != 2 || r.auths.Load() != 1 {
		t.Fatalf("conns %d AUTHs %d: want 2 connections, still 1 AUTH", r.conns.Load(), r.auths.Load())
	}
	setRelaySignInKey(sk)
	pool = nostr.NewSimplePool(ctx, enginePoolRelayOptions())
	fetchAll(t, r.url, 1)
	if r.auths.Load() != 2 {
		t.Fatalf("AUTHs = %d after the key was handed over again, want 2", r.auths.Load())
	}
}

// A relay that accepts the AUTH and still refuses: each REQ is sent again
// once, never in a loop.
func TestNoLoopWhenRelayKeepsRefusing(t *testing.T) {
	r := newAuthRelay(t, func(a *authRelay) { a.refuseAlways = true })
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	if got := fetchAll(t, r.url, 2); got != 0 {
		t.Fatalf("served %d", got)
	}
	time.Sleep(300 * time.Millisecond)
	if r.auths.Load() != 1 || r.reqs.Load() != 4 {
		t.Fatalf("AUTHs %d REQs %d: want 1 AUTH and each REQ sent twice at most", r.auths.Load(), r.reqs.Load())
	}
}

// The own-list policy itself, with the real public-relay check: only public
// wss:// relays in the owner's lists (Write, DM, stored 10002 and 10050),
// never a Vault, a mesh address, LAN or a URL with a token.
func TestRelaySignInOwnListPolicy(t *testing.T) {
	ctx := context.Background()
	savedCfg, savedDB := config, outboxDB
	t.Cleanup(func() { config, outboxDB = savedCfg, savedDB; resetLiveRelayLists(); forgetOwnerRelayLists() })
	db := newTestBackend(t, "outbox")
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	outboxDB = db
	sk := nostr.GeneratePrivateKey()
	config.OwnerPubKey, _ = nostr.GetPublicKey(sk)
	config.BlastrRelays = []string{"wss://write.example.com"}
	config.DmRelays = []string{"wss://dm-file.example.com/"}
	config.ImportSeedRelays = []string{"wss://purplepag.es"}
	config.DesktopVaultURLs = []string{"wss://vault.example.com"}
	config.BlastrRelays = append(config.BlastrRelays, "wss://vault.example.com", "wss://npub1abc.fips", "wss://abc.fips", "wss://abc.fips:443", "wss://npub1x.fips.:443", "wss://ABC.FIPS:7777/", "ws://plain.example.com", "wss://192.168.1.5")
	resetLiveRelayLists()
	forgetOwnerRelayLists()
	save := func(key string, kind int, tags ...nostr.Tag) {
		ev := &nostr.Event{Kind: kind, CreatedAt: nostr.Now(), Tags: tags}
		ev.Sign(key)
		if err := db.SaveEvent(ctx, ev); err != nil {
			t.Fatal(err)
		}
	}
	save(sk, nostr.KindRelayListMetadata, nostr.Tag{"r", "wss://read.example.com", "read"}, nostr.Tag{"r", "wss://both.example.com"})
	save(sk, nostr.KindDMRelayList, nostr.Tag{"relay", "wss://inbox.example.com"})
	save(nostr.GeneratePrivateKey(), nostr.KindRelayListMetadata, nostr.Tag{"r", "wss://stranger.example.com"})

	for url, want := range map[string]bool{
		"wss://write.example.com":      true,
		"wss://dm-file.example.com":    true,
		"wss://read.example.com/":      true,
		"wss://both.example.com":       true,
		"wss://inbox.example.com":      true,
		"wss://purplepag.es":           false, // look-up / import seed only
		"wss://stranger.example.com":   false, // someone else's list
		"wss://vault.example.com":      false, // the owner's own Vault
		"wss://npub1abc.fips":          false, // mesh
		"wss://abc.fips":               false, // mesh (Tron #2813: a port or trailing dot must not hide it)
		"wss://abc.fips:443":           false,
		"wss://npub1x.fips.:443":       false,
		"wss://ABC.FIPS:7777/":         false,
		"ws://plain.example.com":       false,
		"wss://192.168.1.5":            false,
		"wss://write.example.com/?t=x": false,
		"ws://127.0.0.1:4869/tok":      false,
	} {
		if _, got := relaySignInOwnKey(ctx, url); got != want {
			t.Errorf("%s: own = %v, want %v", url, got, want)
		}
	}
}

// Tron #2813: the status book outlives StartRelayC, so a key change must not
// leave a "refused" or "signed-in" from the old key, and with no key a relay
// that refused earlier needs sign-in, not "refused".
func TestRelaySignInKeyChangeResetsBook(t *testing.T) {
	const relay = "wss://paid.example.com"
	sk := signInSetup(t, relay)
	ctx := context.Background()
	auth := func() error {
		ev := &nostr.Event{Kind: nostr.KindClientAuthentication, CreatedAt: nostr.Now(), Tags: nostr.Tags{{"relay", relay}, {"challenge", "c"}}}
		return signRelayAuth(ctx, relay, ev)
	}
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	relaySignIns.mark(relay, relaySignInRefused, "restricted")
	relaySignIns.mark("wss://other.example.com", relaySignInOK, "")
	if err := auth(); !errors.Is(err, errSignInGaveUp) {
		t.Fatalf("refused relay with the same key: %v, want gave up", err)
	}
	// The same key again (Sign in now) forgets the refusal only.
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	if st := relaySignIns.state("wss://other.example.com"); st.State != relaySignInOK {
		t.Fatalf("same key wiped signed-in: %+v", st)
	}
	relaySignIns.mark(relay, relaySignInRefused, "restricted")
	// Key removed (local → bunker): the book empties, and the relay needs sign-in.
	if err := setRelaySignInKey(""); err != nil {
		t.Fatal(err)
	}
	if st := relaySignIns.state("wss://other.example.com"); st.State != "" {
		t.Fatalf("old owner's signed-in survived key removal: %+v", st)
	}
	relaySignIns.mark(relay, relaySignInRefused, "restricted") // even if marked again under no key
	if err := auth(); !errors.Is(err, errSignInNoKey) {
		t.Fatalf("no key: %v, want no key", err)
	}
	if st := relaySignIns.state(relay); st.State != relaySignInNeeded {
		t.Fatalf("no key: state %q, want %q", st.State, relaySignInNeeded)
	}
	// A different key empties the book too.
	relaySignIns.mark(relay, relaySignInOK, "")
	if err := setRelaySignInKey(nostr.GeneratePrivateKey()); err != nil {
		t.Fatal(err)
	}
	if st := relaySignIns.state(relay); st.State != "" {
		t.Fatalf("new key kept old entry: %+v", st)
	}
}

// relay.nostr.net's wording is a sign-in request like any other: signed in to
// when it is the owner's own relay, and only then.
func TestSignInRequestWithAWordInFront(t *testing.T) {
	worded := func(a *authRelay) { a.reason = "ERROR: auth-required: pay up" }
	own, other, noKey := newAuthRelay(t, worded), newAuthRelay(t, worded), newAuthRelay(t, worded)
	sk := signInSetup(t, own.url)
	setRelaySignInKey(sk)
	if got := fetchAll(t, own.url, 2); got != 2 || own.auths.Load() != 1 || own.signers[0] != config.OwnerPubKey {
		t.Fatalf("served %d of 2 REQs with %d AUTHs", got, own.auths.Load())
	}
	if got := fetchAll(t, other.url, 1); got != 0 || other.auths.Load() != 0 {
		t.Fatalf("a relay not in the owner's lists: served %d, AUTHs %d", got, other.auths.Load())
	}
	signInSetup(t, noKey.url)
	res := blast(context.Background(), signInNote(t, sk))
	if noKey.auths.Load() != 0 || res.rejected != 0 || res.failed != 1 || noKey.events.Load() != 1 {
		t.Fatalf("no key: %d AUTHs, %d EVENTs, %+v; want 0, 1 and the post kept for later", noKey.auths.Load(), noKey.events.Load(), res)
	}
}

func TestBlastSignsInWithAWordInFront(t *testing.T) {
	r := newAuthRelay(t, func(a *authRelay) { a.reason = "ERROR: auth-required: pay up" })
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	if res := blast(context.Background(), signInNote(t, sk)); res.accepted != 1 || r.auths.Load() != 1 || r.events.Load() != 2 {
		t.Fatalf("accepted %d, AUTHs %d, EVENTs %d; want 1, 1, 2", res.accepted, r.auths.Load(), r.events.Load())
	}
}

// The words further into a message ask for nothing.
func TestMentionOfSignInSignsNothing(t *testing.T) {
	r := newAuthRelay(t, func(a *authRelay) { a.reason = "blocked: we say auth-required: to strangers" })
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	got := fetchAll(t, r.url, 1)
	res := blast(context.Background(), signInNote(t, sk))
	if got != 0 || r.auths.Load() != 0 || res.rejected != 1 {
		t.Fatalf("served %d, AUTHs %d, %+v; want no AUTH and the relay's refusal", got, r.auths.Load(), res)
	}
}
