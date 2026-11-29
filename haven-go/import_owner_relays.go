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
