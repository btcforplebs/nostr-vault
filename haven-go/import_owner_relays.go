package main

import (
	"context"
	"slices"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The import of the owner's own posts also reads the owner's own outboxes
// (outbox model, row G-O2): the write relays of their kind 10002, where
// their notes were published. The seed relays (the Import list, or a box's
// fixed one) are someone's guess at where the history lives; the outboxes
// are where it was sent. Each extra relay is one more lane of
// importOwnerNotes, so a slow or dead one only delays its own notes.

// ownerImportListWait: how long to wait for the owner's 10002 from the seed
// relays when the vault holds none yet (a first import). Short, and ended by
// the first list that comes back: the lanes wait on it, and a silent seed
// relay must not hold the whole import (import_paging_test.go).
const ownerImportListWait = 2 * time.Second

// importOwnerRelays is importRelays plus the owner's write relays (public
// wss, none banned, at most ownerBlastrMax), once each, seeds first.
func importOwnerRelays(ctx context.Context) []string {
	seeds := importRelays()
	return withOwnerOutboxes(seeds, ownerOutboxesForImport(ctx, seeds))
}

// withOwnerOutboxes appends outboxes not already among seeds (as
// nostr.NormalizeURL spells them).
func withOwnerOutboxes(seeds, outboxes []string) []string {
	out := slices.Clone(seeds)
	have := map[string]bool{}
	for _, s := range seeds {
		have[nostr.NormalizeURL(s)] = true
	}
	for _, o := range outboxes {
		if n := nostr.NormalizeURL(o); !have[n] {
			have[n] = true
			out = append(out, o)
		}
	}
	return out
}

// ownerOutboxesForImport reads the owner's newest kind 10002 from the vault,
// or, with none stored, from the seed relays (bounded by
// ownerImportListWait), and returns its write relays.
func ownerOutboxesForImport(ctx context.Context, seeds []string) []string {
	if config.OwnerPubKey == "" {
		return nil
	}
	filter := nostr.Filter{Kinds: []int{nostr.KindRelayListMetadata}, Authors: []string{config.OwnerPubKey}}
	var newest *nostr.Event
	keep := func(ev *nostr.Event) {
		if ev != nil && ev.PubKey == config.OwnerPubKey && ev.Kind == nostr.KindRelayListMetadata && (newest == nil || ev.CreatedAt > newest.CreatedAt) {
			newest = ev
		}
	}
	if outboxDB != nil {
		if ch, err := outboxDB.QueryEvents(ctx, filter); err == nil {
			for ev := range ch {
				keep(ev)
			}
		}
	}
	if newest == nil && pool != nil && len(seeds) > 0 {
		fctx, cancel := context.WithTimeout(ctx, ownerImportListWait)
		for ie := range pool.FetchMany(fctx, seeds, filter) {
			keep(ie.Event)
			if newest != nil {
				break // the first relay with a list is enough; the rest are cut off by cancel
			}
		}
		cancel()
	}
	if newest == nil {
		return nil
	}
	return ownerWriteRelays(newest)
}

// importMaxInboxRelays: how many of the owner's own relays importTaggedRelays
// adds. importDMPlaces of those are kept for DM relays, so a long read list
// never crowds out old messages; places one kind leaves free go to the other.
const (
	importMaxInboxRelays = 5
	importDMPlaces       = 2
)

// importTaggedRelays are the relays the owner's old replies, zaps and
// messages are asked from. In the apps that is importRelays alone: the app
// already puts the owner's read relays in the Import file
// (VaultSeedRelays.swift, VaultSeedRelays.kt). A box has no app to do that,
// so there the owner's read and DM relays are added here.
// BlastrFromOwnerList is what says box: only havend's engine env sets it
// (internal/box engineenv.go), for the same reason.
func importTaggedRelays(ctx context.Context) []string {
	relays := importRelays()
	if !config.BlastrFromOwnerList || config.OwnerPubKey == "" {
		return relays
	}
	// Skip every seed, also one that just failed the connect check: it is
	// already reported as unreachable.
	skip := slices.Concat(relays, importSeedRelays())
	lists := accountRelayLists(ctx, []string{config.OwnerPubKey})[config.OwnerPubKey]
	return slices.Concat(relays, pickImportInboxRelays(lists, skip))
}

// pickImportInboxRelays picks from the owner's 10002 (read relays) and 10050
// (DM relays): public hosts only (outboxRelayKey), once each, none in skip.
// Unlike the live inbox (pickAccountInboxRelays) it keeps a relay that is on
// hold (banned or rate-limited): the pool's dial gate refuses it, so the
// import reports it unread. Left out here, the import would say "done" with
// that relay never asked (Tron, PR 4098).
func pickImportInboxRelays(lists map[int]*nostr.Event, skip []string) []string {
	seen := map[string]bool{}
	for _, r := range skip {
		seen[nostr.NormalizeURL(r)] = true
	}
	var out []string
	// add takes kind's relays until out holds upTo.
	add := func(kind, upTo int) {
		for _, r := range inboxRelaysOf(map[int]*nostr.Event{kind: lists[kind]}) {
			key, ok := outboxRelayKey(r)
			if len(out) >= upTo || !ok || seen[nostr.NormalizeURL(key)] {
				continue
			}
			seen[nostr.NormalizeURL(key)] = true
			out = append(out, key)
		}
	}
	add(nostr.KindDMRelayList, importDMPlaces)
	add(nostr.KindRelayListMetadata, importMaxInboxRelays)
	add(nostr.KindDMRelayList, importMaxInboxRelays)
	return out
}
