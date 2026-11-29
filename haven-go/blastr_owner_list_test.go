package main

import (
	"context"
	"slices"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// G-O1: with BlastrFromOwnerList on, the blastr list is the owner's own
// kind 10002 write relays (public wss only); the Write file stands in until a
// list is stored, and a newer list replaces it.
func TestBlastrFollowsOwnersRelayList(t *testing.T) {
	ctx := context.Background()
	savedDB, savedCfg := outboxDB, config
	t.Cleanup(func() { outboxDB, config = savedDB, savedCfg; resetLiveRelayLists(); forgetOwnerBlastr() })
	db := newTestBackend(t, "outbox")
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	outboxDB = db

	sk := nostr.GeneratePrivateKey()
	owner, _ := nostr.GetPublicKey(sk)
	stranger := nostr.GeneratePrivateKey()
	config.OwnerPubKey = owner
	config.BlastrRelays = []string{"wss://file.example.com"}
	config.BlastrFromOwnerList = true
	resetLiveRelayLists()
	forgetOwnerBlastr()

	if got := blastrRelays(); !slices.Equal(got, []string{"wss://file.example.com"}) {
		t.Fatalf("no 10002 stored: want the file's list, got %v", got)
	}

	list := func(key string, at nostr.Timestamp, tags ...nostr.Tag) *nostr.Event {
		ev := &nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: at, Tags: tags}
		if err := ev.Sign(key); err != nil {
			t.Fatal(err)
		}
		if err := db.SaveEvent(ctx, ev); err != nil {
			t.Fatal(err)
		}
		return ev
	}
	list(sk, 100,
		nostr.Tag{"r", "wss://Out.Example.com/"},
		nostr.Tag{"r", "wss://in.example.com", "read"},
		nostr.Tag{"r", "wss://both.example.com"},
		nostr.Tag{"r", "ws://192.168.1.5:4869", "write"},
		nostr.Tag{"r", "wss://127.0.0.1", "write"},
		nostr.Tag{"r", "wss://out.example.com", "write"},
	)
	// Someone else's list in the vault never counts.
	list(stranger, 200, nostr.Tag{"r", "wss://stranger.example.com"})
	forgetOwnerBlastr()
	want := []string{"wss://out.example.com", "wss://both.example.com"}
	if got := blastrRelays(); !slices.Equal(got, want) {
		t.Fatalf("owner's write relays: want %v, got %v", want, got)
	}

	// A newer list (a Save on another device) replaces it once the cache is due.
	list(sk, 300, nostr.Tag{"r", "wss://new.example.com"})
	if got := blastrRelays(); !slices.Equal(got, want) {
		t.Fatalf("within the TTL the cached list stands: got %v", got)
	}
	forgetOwnerBlastr()
	if got := blastrRelays(); !slices.Equal(got, []string{"wss://new.example.com"}) {
		t.Fatalf("newer list: got %v", got)
	}

	// A relay banned while the list is read stays listed: the ban is
	// temporary and the dial gate skips it at send time, but this list is
	// cached by ID, so a ban filtered here would outlive itself (#2778 review).
	banned := nostr.NormalizeURL("wss://new.example.com")
	relayBans.Store(banned, time.Now())
	t.Cleanup(func() { relayBans.Delete(banned) })
	forgetOwnerBlastr()
	if got := blastrRelays(); !slices.Equal(got, []string{"wss://new.example.com"}) {
		t.Fatalf("banned at read time: want it kept, got %v", got)
	}
	relayBans.Delete(banned)

	// A list with no usable write relay: the file's list again, not nothing.
	list(sk, 400, nostr.Tag{"r", "wss://only-read.example.com", "read"}, nostr.Tag{"r", "ws://10.0.0.2"})
	forgetOwnerBlastr()
	if got := blastrRelays(); !slices.Equal(got, []string{"wss://file.example.com"}) {
		t.Fatalf("no usable write relay: want the file's list, got %v", got)
	}

	// Off (the Mac and the phones, whose app writes the file): the file only.
	config.BlastrFromOwnerList = false
	list(sk, 500, nostr.Tag{"r", "wss://new.example.com"})
	forgetOwnerBlastr()
	if got := blastrRelays(); !slices.Equal(got, []string{"wss://file.example.com"}) {
		t.Fatalf("setting off: want the file's list, got %v", got)
	}
}
