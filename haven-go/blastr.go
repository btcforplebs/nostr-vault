package main

import (
	"context"
	"errors"
	"log/slog"
	"math"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/pkg/runsafe"
)

// blastResult counts how each blastr relay answered one publish.
type blastResult struct {
	accepted int
	rejected int // answered OK false: sending the same note again gets the same answer
	failed   int // no answer (offline, timeout, dropped socket): worth retrying later
	unsigned int // of those, the owner's that got no sign-in for want of the Never Connect list
}

type publishOutcome int

const (
	publishFailed publishOutcome = iota
	publishAccepted
	publishRejected
	publishUnsigned
)

// isRejection reports whether a publish error is the relay's own OK false.
// go-nostr reports those as "msg: <reason>". A relay error, rate limit or
// AUTH request changes with time, so those count as failures to retry later.
func isRejection(err error) bool {
	reason, ok := strings.CutPrefix(err.Error(), "msg: ")
	if !ok {
		return false
	}
	// NIP-01 prefixes that say "not now" rather than "never": a relay
	// error, a rate limit, or a relay that wants AUTH first.
	if nostr.IsAuthRequired(reason) {
		return false
	}
	for _, transient := range []string{"error:", "rate-limited:"} {
		if strings.HasPrefix(reason, transient) {
			return false
		}
	}
	return !strings.Contains(reason, "rate-limited")
}

// blast publishes ev to every blastr relay and reports how they answered.
func blast(ctx context.Context, ev *nostr.Event) blastResult {
	var accepted, rejected, failed, unsigned atomic.Int32
	var wg sync.WaitGroup
	timeout := time.Second * time.Duration(config.BlastrTimeoutSeconds)
	const maxRetries = 2

	for _, url := range blastrRelays() {
		wg.Add(1)
		go func(relayURL string) {
			// wg.Done must run even if publishing panics, otherwise
			// wg.Wait() below blocks this goroutine's parent forever.
			defer wg.Done()
			outcome := publishFailed
			runsafe.Run("blastr.publish", func() {
				outcome = publishWithRetry(ctx, relayURL, ev, timeout, maxRetries)
			})
			switch outcome {
			case publishAccepted:
				accepted.Add(1)
			case publishRejected:
				rejected.Add(1)
			case publishUnsigned:
				failed.Add(1)
				unsigned.Add(1)
			default:
				failed.Add(1)
			}
		}(url)
	}

	wg.Wait()
	res := blastResult{accepted: int(accepted.Load()), rejected: int(rejected.Load()), failed: int(failed.Load()), unsigned: int(unsigned.Load())}
	slog.Info("🔫 blasted event", "id", ev.ID, "kind", ev.Kind, "relays", res.accepted, "rejected", res.rejected, "failed", res.failed)
	return res
}

// publishWithRetry tries one relay up to maxRetries+1 times, backing off
// between tries. A rejection ends it at once: the relay has read the note and
// said no, and the old back-to-back retries sent the same bytes three times
// for the same answer.
//
// Each relay's failures log at Debug: one line per relay per try, with the
// relay's error text, was a large share of the relay log on a busy vault, and
// the app parses every line. The per-event "blasted event" line (blast) keeps
// the accepted / rejected / failed counts at Info.
func publishWithRetry(ctx context.Context, relayURL string, ev *nostr.Event, timeout time.Duration, maxRetries int) publishOutcome {
	sleep := func(attempt int) bool {
		select {
		case <-ctx.Done():
			return false
		case <-time.After(time.Duration(math.Pow(2, float64(attempt))) * time.Second):
			return true
		}
	}
	known := neverConnect.isKnown()
	for attempt := 0; attempt <= maxRetries; attempt++ {
		pubCtx, cancel := context.WithTimeout(ctx, timeout)
		// Another of the owner's devices stores it without blasting it again.
		relay, err := pool.EnsureRelay(ownDeviceWriteURL(relayURL))
		if err != nil {
			cancel()
			if attempt < maxRetries && sleep(attempt) {
				continue
			}
			slog.Debug("⛓️‍💥 error connecting to relay", "relay", relayURL, "error", err)
			return publishFailed
		}

		err = relay.Publish(pubCtx, *ev)
		cancel()
		if err == nil {
			return publishAccepted
		}
		if nostr.IsAuthRequired(err.Error()) {
			// The connection already signed in once, or can't (not the
			// owner's relay, no owner key): sending again now gets the same
			// answer. Not a rejection, so the note stays queued for later.
			slog.Debug("🔑 relay wants sign-in, not retrying now", "relay", relayURL, "id", ev.ID, "reason", err)
			if _, own := relaySignInOwnKey(ctx, relayURL); own && !known && relaySignInKey.Load() != nil {
				return publishUnsigned
			}
			return publishFailed
		}
		if isRejection(err) {
			slog.Debug("🚫 relay rejected event, not retrying", "relay", relayURL, "id", ev.ID, "reason", err)
			return publishRejected
		}
		if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
			slog.Debug("🚫 timeout publishing to relay", "relay", relayURL, "timeout", timeout, "attempt", attempt+1)
		} else {
			slog.Debug("🚫 error publishing to relay", "relay", relayURL, "error", err, "attempt", attempt+1)
		}
		if attempt < maxRetries && !sleep(attempt) {
			break
		}
	}
	return publishFailed
}
