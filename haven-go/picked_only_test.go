package main

import (
	"context"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

func pickedNote(t *testing.T, sk string, tags ...nostr.Tag) *nostr.Event {
	t.Helper()
	ev := &nostr.Event{Kind: 1, CreatedAt: nostr.Now() - 60, Content: "only for the picked relay", Tags: tags}
	if err := ev.Sign(sk); err != nil {
		t.Fatal(err)
	}
	return ev
}

func (m *fakeMac) holds(t *testing.T, id string) bool {
	t.Helper()
	got, err := m.store.QuerySync(context.Background(), nostr.Filter{IDs: []string{id}})
	if err != nil {
		t.Fatal(err)
	}
	return len(got) == 1
}

// Tron's test (2026-12-30): a post for one picked relay, after two rounds of
// the owner's two-way sync with that relay and another of the owner's. An
// ordinary note beside it still goes everywhere.
func TestPickedOnlyPostIsNotUploadedByTheSync(t *testing.T) {
	for name, vaultPicked := range map[string]bool{"pulled from the picked relay": false, "own vault picked": true} {
		t.Run(name, func(t *testing.T) {
			skipWithoutSockets(t)
			f := newDMFixture(t)
			fs = afero.NewMemMapFs()
			picked, other := newFakeMac(t, true, 0), newFakeMac(t, true, 0)
			only, ordinary := pickedNote(t, f.aSK, pickedOnlyTag), pickedNote(t, f.aSK)
			for _, ev := range []*nostr.Event{only, ordinary} {
				if vaultPicked {
					save(t, outboxDB, ev) // what ?pulled=1 leaves behind
				} else {
					save(t, picked.store.Store, ev)
				}
			}
			for range 2 {
				// A new sync each round: nothing is remembered but the stored note.
				c := catchupSync{
					outbox: &outboxNegStore{outbox: eventstore.RelayWrapper{Store: outboxDB}, tombs: newTestTombs(t)},
					pTags:  []string{f.a}, since: nostr.Now() - 30*day,
					isSeed: func(string) bool { return true },
				}
				c.ownerEvents(f.ctx, []string{picked.url, other.url})
			}
			if !outboxHolds(f.ctx, only.ID) || !outboxHolds(f.ctx, ordinary.ID) {
				t.Error("the vault lost a note")
			}
			if other.holds(t, only.ID) || (vaultPicked && picked.holds(t, only.ID)) {
				t.Error("the post reached a relay that was not picked")
			}
			if !other.holds(t, ordinary.ID) {
				t.Error("an ordinary note no longer syncs")
			}
		})
	}
}

// Written to the vault first-hand, as when the app can't tell that a picked
// address is the owner's own vault: kept, not blasted.
func TestPickedOnlyPostIsNotBlasted(t *testing.T) {
	sk, _ := withOwner(t)
	db := withOutbox(t)
	relay := khatru.NewRelay()
	var mu sync.Mutex
	blasted := map[string]bool{}
	wireOutboxWrites(relay, db, func(ev *nostr.Event) {
		mu.Lock()
		defer mu.Unlock()
		blasted[ev.ID] = true
	})
	only, ordinary := pickedNote(t, sk, pickedOnlyTag), pickedNote(t, sk, nostr.Tag{"nostr-vault"}, nostr.Tag{"t", "picked-relays-only"})
	for _, ev := range []*nostr.Event{only, ordinary} {
		if _, err := relay.AddEvent(connCtx("/"), ev); err != nil {
			t.Fatal(err)
		}
	}
	if !outboxHolds(context.Background(), only.ID) {
		t.Error("not stored")
	}
	if blasted[only.ID] {
		t.Error("blasted")
	}
	if !blasted[ordinary.ID] {
		t.Error("an ordinary note was not blasted")
	}
}

// One left in the blast queue on disk is dropped, not sent.
func TestQueuedPickedOnlyPostIsDropped(t *testing.T) {
	skipWithoutSockets(t)
	other := newFakeMac(t, false, 0)
	ctx, sk := blastTestSetup(t, other.url)
	only, ordinary := pickedNote(t, sk, pickedOnlyTag), pickedNote(t, sk)
	before := openBlastQueue(blastPendingFile)
	before.keepUntried(only)
	before.keepUntried(ordinary)
	before.flush()
	q := openBlastQueue(blastPendingFile)
	if n := len(q.snapshot()); n != 2 {
		t.Fatalf("%d queued, want 2", n)
	}
	retryPendingOnce(ctx, q)
	if other.holds(t, only.ID) {
		t.Error("sent from the queue")
	}
	if !other.holds(t, ordinary.ID) {
		t.Error("an ordinary queued note was not sent")
	}
	if n := len(q.snapshot()); n != 0 {
		t.Errorf("%d still queued", n)
	}
}

// Handed over by a paired phone to be sent for it: refused, neither kept nor sent.
func TestMeshPublishForMeRefusesAPickedOnlyPost(t *testing.T) {
	h := startPublishHaven(t)
	blasted := publishBlastTarget(t)
	door := startMeshDoor(t)
	vault, phone := newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	ws, code := dialDoorAs(t, door, "/", deviceBlobAuth(t, phone, "publish", "", vault.pk, time.Now().Add(4*time.Minute)))
	if code != 0 {
		t.Fatalf("paired publish connection refused: %d", code)
	}
	only := pickedNote(t, h.ownerSK, pickedOnlyTag)
	if ok, msg := ws.publish(*only); ok || !strings.HasPrefix(msg, "blocked:") {
		t.Errorf("ok %v %q, want OK false blocked:", ok, msg)
	}
	if waitBlasted(blasted, only.ID, 300*time.Millisecond) {
		t.Error("blasted")
	}
}
