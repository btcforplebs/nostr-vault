package main

import (
	"context"
	"slices"
	"testing"

	"github.com/nbd-wtf/go-nostr"
)

// G-O2: the owner's import also reads their own outboxes (their kind 10002
// write relays), after the seeds, once each, public wss only.
func TestImportOwnerRelaysAddsTheOwnersOutboxes(t *testing.T) {
	ctx := context.Background()
	savedDB, savedCfg, savedPool := outboxDB, config, pool
	t.Cleanup(func() { outboxDB, config, pool = savedDB, savedCfg, savedPool; resetLiveRelayLists(); reachableImportRelays.Store(nil) })
	pool = nil // nothing is dialled: with no list stored, no outbox is added
	db := newTestBackend(t, "outbox")
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	outboxDB = db
	sk := nostr.GeneratePrivateKey()
	owner, _ := nostr.GetPublicKey(sk)
	config.OwnerPubKey = owner
	config.ImportSeedRelays = []string{"wss://seed.example.com", "wss://shared.example.com"}
	resetLiveRelayLists()
	reachableImportRelays.Store(nil)

	if got := importOwnerRelays(ctx); !slices.Equal(got, config.ImportSeedRelays) {
		t.Fatalf("no list stored: the seeds only, got %v", got)
	}
	ev := &nostr.Event{Kind: nostr.KindRelayListMetadata, CreatedAt: 100, Tags: nostr.Tags{
		{"r", "wss://Shared.Example.com/"}, {"r", "wss://out.example.com", "write"},
		{"r", "wss://in.example.com", "read"}, {"r", "ws://192.168.1.5:4869"},
	}}
	if err := ev.Sign(sk); err != nil {
		t.Fatal(err)
	}
	if err := db.SaveEvent(ctx, ev); err != nil {
		t.Fatal(err)
	}
	want := []string{"wss://seed.example.com", "wss://shared.example.com", "wss://out.example.com"}
	if got := importOwnerRelays(ctx); !slices.Equal(got, want) {
		t.Fatalf("want %v, got %v", want, got)
	}
}
