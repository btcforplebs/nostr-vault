package main

import (
	"context"
	"errors"
	"log"
	"log/slog"
	"slices"
	"time"

	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/internal/negsync"
)

// catchupSync is the NIP-77 half of a catch-up round. The round takes your own
// events from every relay before anyone else's: whether a kind 4 from someone
// you don't follow is kept depends on your having written to them
// (dm_written_to.go), and that message may be one this round brings.
type catchupSync struct {
	inbox  *inboxNegStore
	outbox *outboxNegStore
	pTags  []string
	since  nostr.Timestamp
	// isSeed: owner events sync (both ways, to heal gaps) only with seed
	// relays; DM relays reject public kinds.
	isSeed func(url string) bool
}

// negRelayTimeout bounds one reconciliation with one relay.
const negRelayTimeout = 90 * time.Second

// ownerEvents syncs the owner's events with the relays that speak NIP-77, one
// after another to keep mobile CPU and battery use flat. It returns the relays
// to sync the inbox with, and those that need plain pulls instead.
func (c catchupSync) ownerEvents(ctx context.Context, relays []string) (neg, plain []string) {
	filter := nostr.Filter{Authors: c.pTags, Since: &c.since}
	var vec *negsync.LocalVector
	noVec := false
	for _, url := range relays {
		if ctx.Err() != nil {
			return neg, plain
		}
		if relayHeld(url) {
			continue
		}
		if !relaySupportsNegentropy(ctx, url) {
			plain = append(plain, url)
			continue
		}
		if c.isSeed(url) && !noVec {
			if vec == nil {
				var err error
				if vec, err = negsync.BuildVector(ctx, c.outbox, filter); err != nil {
					slog.Warn("negentropy owner vector build failed, skipping owner sync this round", "err", err)
					noVec = true
				}
			}
			if vec != nil {
				rctx, cancel := context.WithTimeout(ctx, negRelayTimeout)
				stats, err := negsync.SyncWithVector(rctx, c.outbox.uploadingTo(url), vec, ownDeviceWriteURL(url), filter, negsync.Both, uploadMemoFor(url))
				cancel()
				switch {
				case err == nil:
					log.Printf("📤 negentropy owner sync %s: %d down / %d up", url, stats.Downloaded, stats.Uploaded)
				case errors.Is(err, negsync.ErrUnsupported), errors.Is(err, context.DeadlineExceeded):
					// The inbox sync would end the same way, after the same wait.
					plain = c.failed(plain, url, err)
					continue
				default:
					// Often about this filter or the upload alone: the inbox
					// sync still gets its try.
					slog.Warn("negentropy owner sync failed", "relay", url, "err", err)
				}
			}
		}
		neg = append(neg, url)
	}
	return neg, plain
}

// inboxEvents syncs the inbox with relays and returns those that need a plain
// pull instead.
func (c catchupSync) inboxEvents(ctx context.Context, relays []string) (plain []string) {
	if len(relays) == 0 {
		return nil
	}
	filter := inboxTaggedFilter(c.pTags, &c.since)
	// One vector per round, reused across relays: the build materializes and
	// JSON-decodes the whole windowed local set, which dwarfs the per-relay
	// reconciliation cost. Events downloaded from an earlier relay this round
	// aren't in the reused vector for later ones: they get re-offered and
	// deduped by the store, far cheaper than a fresh full-store query per relay.
	vec, err := negsync.BuildVector(ctx, c.inbox, filter)
	if err != nil {
		slog.Warn("negentropy inbox vector build failed, plain catch-up this round", "err", err)
		return relays
	}
	for _, url := range relays {
		if ctx.Err() != nil {
			return plain
		}
		rctx, cancel := context.WithTimeout(ctx, negRelayTimeout)
		stats, err := negsync.SyncWithVector(rctx, c.inbox, vec, url, filter, negsync.Down)
		cancel()
		if err != nil {
			plain = c.failed(plain, url, err)
			continue
		}
		markNegentropySupported(url)
		log.Printf("📥 negentropy inbox sync %s: %d new (local set %d)", url, stats.Downloaded, stats.LocalHave)
	}
	return plain
}

// failed notes why a relay's reconciliation failed and adds it to plain.
func (c catchupSync) failed(plain []string, url string, err error) []string {
	switch {
	case errors.Is(err, negsync.ErrUnsupported):
		log.Println("ℹ️ no NIP-77 support, using plain catch-up for", url)
		markNegentropyUnsupported(url)
	case errors.Is(err, negsync.ErrRefused):
		// The refusal (e.g. "blocked: too many query results") is
		// deterministic for this filter: re-probing every round hammers the
		// relay into rate-limiting us (damus 503s). Cache like unsupported for
		// the retry TTL.
		slog.Warn("negentropy sync refused, plain catch-up until retry TTL", "relay", url, "err", err)
		markNegentropyUnsupported(url)
		noteRelayAnswer(url, err)
	default:
		noteRelayAnswer(url, err)
		slog.Warn("negentropy sync failed, plain catch-up this round", "relay", url, "err", err)
	}
	return append(plain, url)
}

// catchupPulls is what a round does, in the order catchupOrder runs it.
type catchupPulls struct {
	ownerNeg func(relays []string) (neg, plain []string) // nil: NIP-77 is off
	inboxNeg func(relays []string) (plain []string)
	owner    func(relays []string) bool // a plain pull; whether any relay answered
	inbox    func(relays []string) bool
	recheck  func() // look again at what was refused earlier
}

// catchupOrder runs one round: your own events from every relay, then the
// recheck, then the inbox. A relay whose inbox sync fails gets both plain
// pulls, its owner events first again. pulled is whether plain pulls were needed,
// answered whether they were answered (true when none was needed).
func catchupOrder(ctx context.Context, relays []string, p catchupPulls) (answered, pulled bool) {
	neg, plain := []string(nil), relays
	if p.ownerNeg != nil {
		neg, plain = p.ownerNeg(relays)
	}
	ownerOK := len(plain) > 0 && ctx.Err() == nil && p.owner(plain)
	p.recheck()
	if len(neg) > 0 && ctx.Err() == nil {
		if failed := p.inboxNeg(neg); len(failed) > 0 && ctx.Err() == nil {
			ownerOK = p.owner(failed) || ownerOK
			p.recheck()
			plain = slices.Concat(plain, failed)
		}
	}
	if ctx.Err() != nil {
		return false, false
	}
	if len(plain) == 0 {
		return true, false
	}
	return p.inbox(plain) && ownerOK, true
}
