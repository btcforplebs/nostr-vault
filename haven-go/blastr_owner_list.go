package main

import (
	"context"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The box's broadcast follows the owner's own relay list (outbox model,
// row G-O1). On the Mac and the phones the app writes relays_blastr.json
// from the owner's kind 10002 every time Settings > Relays saves. A box has
// no app to do that: it wrote a fixed starter list once and never changed
// it, so a box vault posted to relays the owner never chose (one of them
// dead) and missed the ones they did. With BlastrFromOwnerList set (the box
// sets HAVEN_BLASTR_FROM_OWNER_LIST=1), the blastr relays are the write
// relays of the owner's newest kind 10002 in this vault: "r" tags with no
// marker or marked "write" (NIP-65), public wss:// by host name only. A
// banned relay stays listed; the pool's dial gate skips it while banned.
// The file's list is the fallback while no 10002 is stored or none
// of its write relays qualifies. A new 10002 (a Save on any device, kept
// here by the owner catch-up) is picked up within ownerBlastrTTL.

const (
	ownerBlastrTTL = 30 * time.Second
	// ownerBlastrMax: a list longer than this is cut; other apps read only a
	// few outboxes anyway (plan §3: 2-4 is the norm).
	ownerBlastrMax = 8
)

var ownerBlastr struct {
	sync.Mutex
	at     time.Time
	listID string
	relays []string
}

// ownerBlastrRelays returns the owner's write relays from their newest
// stored kind 10002, or nil when the setting is off, no list is stored, or
// none of its write relays qualifies.
func ownerBlastrRelays(ctx context.Context) []string {
	if !config.BlastrFromOwnerList || config.OwnerPubKey == "" || outboxDB == nil {
		return nil
	}
	ownerBlastr.Lock()
	defer ownerBlastr.Unlock()
	if !ownerBlastr.at.IsZero() && time.Since(ownerBlastr.at) < ownerBlastrTTL {
		return ownerBlastr.relays
	}
	ownerBlastr.at = time.Now()
	qctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	ch, err := outboxDB.QueryEvents(qctx, nostr.Filter{Kinds: []int{nostr.KindRelayListMetadata}, Authors: []string{config.OwnerPubKey}})
	if err != nil {
		return ownerBlastr.relays // keep what was known: a failed read is not a new list
	}
	var newest *nostr.Event
	for ev := range ch {
		if ev != nil && ev.PubKey == config.OwnerPubKey && ev.Kind == nostr.KindRelayListMetadata && (newest == nil || ev.CreatedAt > newest.CreatedAt) {
			newest = ev
		}
	}
	if newest == nil {
		ownerBlastr.listID, ownerBlastr.relays = "", nil
		return nil
	}
	if newest.ID != ownerBlastr.listID {
		ownerBlastr.listID, ownerBlastr.relays = newest.ID, ownerWriteRelays(newest)
	}
	return ownerBlastr.relays
}

// ownerWriteRelays picks a kind 10002's write relays (no marker, or
// "write"), as outboxRelayKey normalises them, once each, at most
// ownerBlastrMax. Bans are not filtered here: this result is cached per
// list ID, and a 24 h ban would outlive itself. The pool's dial gate
// (poolDialGate) skips a banned relay at send time instead.
func ownerWriteRelays(ev *nostr.Event) []string {
	var out []string
	seen := map[string]bool{}
	for _, tag := range ev.Tags {
		if len(tag) < 2 || tag[0] != "r" {
			continue
		}
		if len(tag) >= 3 && tag[2] != "" && tag[2] != "write" {
			continue
		}
		key, ok := outboxRelayKey(tag[1])
		if !ok || seen[key] {
			continue
		}
		seen[key] = true
		out = append(out, key)
		if len(out) >= ownerBlastrMax {
			break
		}
	}
	return out
}

// forgetOwnerBlastr drops the cached list (tests).
func forgetOwnerBlastr() {
	ownerBlastr.Lock()
	defer ownerBlastr.Unlock()
	ownerBlastr.at, ownerBlastr.listID, ownerBlastr.relays = time.Time{}, "", nil
}
