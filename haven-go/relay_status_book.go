package main

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// ─── Relay status book ──────────────────────────────────────────────────────
//
// One place every engine pool dial asks before it connects, and the one place
// that hears how each dial ended (RESEARCH/NV_RELAY_LOADING_HOLISTIC_PLAN
// _2026_12_11.md §2, Pool). It sits over the two holds the engine already
// had and adds a third:
//
//   - refused (relay_ban.go): HTTP 403 / 503 on the upgrade or a "banned"
//     answer. Skipped for 24 h.
//   - unreachable (relay_unreachable.go): no route, DNS, connect timeout.
//     5 s doubling, up to 2 min on screen / 10 min in the background.
//   - rate-limited (here): HTTP 429 on the upgrade, or a CLOSED / NOTICE that
//     says "rate-limited:" or "too many requests". 15 min doubling, up to
//     24 h. Before this, a 429 was a flat 24 h ban; now one 429 costs 15 min
//     and only a relay that keeps saying it reaches the full day.
//
// The book also keeps, per relay, when a dial last got through and the last
// error, so a Settings line or the Router can read one answer for a relay.

const (
	rateLimitFirstHold    = 15 * time.Minute
	rateLimitMaxHold      = 24 * time.Hour
	rateLimitForgetAfter  = 24 * time.Hour // a 429 this old starts the ladder over
	rateLimitMaxDoublings = 8              // 15 min << 7 > 24 h already

	statusBookMaxEntries = 4096 // relays remembered for last-ok / last-error
)

// Relay states as the book reports them.
const (
	relayStateOK          = "ok"
	relayStateUnknown     = "unknown"
	relayStateRefused     = "refused"
	relayStateRateLimited = "rate_limited"
	relayStateUnreachable = "unreachable"
)

// relayStatus is one relay's line in the book.
type relayStatus struct {
	URL         string `json:"url"`
	State       string `json:"state"`
	HeldUntil   int64  `json:"held_until,omitempty"` // unix seconds; 0 = may be dialled
	LastOK      int64  `json:"last_ok,omitempty"`
	LastError   string `json:"last_error,omitempty"`
	LastErrorAt int64  `json:"last_error_at,omitempty"`
}

type rateLimitHold struct {
	at      time.Time
	strikes int
	lifted  bool // an import's one retry lifted the hold; strikes stay
}

type statusSeen struct {
	lastOK    time.Time
	lastErr   string
	lastErrAt time.Time
}

type relayStatusBook struct {
	mu   sync.Mutex
	now  func() time.Time
	rate map[string]rateLimitHold
	seen map[string]statusSeen
}

func newRelayStatusBook() *relayStatusBook {
	return &relayStatusBook{now: time.Now, rate: map[string]rateLimitHold{}, seen: map[string]statusSeen{}}
}

// relayStatuses is the engine's book. Every engine pool's dial gate reads it.
var relayStatuses = newRelayStatusBook()

func rateLimitHoldFor(strikes int) time.Duration {
	return min(rateLimitFirstHold<<min(strikes-1, rateLimitMaxDoublings), rateLimitMaxHold)
}

// rateLimitLeft is how long url is still held for rate limiting; 0 if not.
func (b *relayStatusBook) rateLimitLeft(key string) time.Duration {
	b.mu.Lock()
	defer b.mu.Unlock()
	h, ok := b.rate[key]
	if !ok || h.lifted {
		return 0
	}
	return max(h.at.Add(rateLimitHoldFor(h.strikes)).Sub(b.now()), 0)
}

// rateLimitedSince: when url's current rate hold began, if it is held now.
func (b *relayStatusBook) rateLimitedSince(rawURL string) (time.Time, bool) {
	key := nostr.NormalizeURL(rawURL)
	if b.rateLimitLeft(key) <= 0 {
		return time.Time{}, false
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.rate[key].at, true
}

// liftRateLimit ends url's rate hold now and keeps its strikes, so the next
// 429 holds it longer (importRetryAfterRefusal).
func (b *relayStatusBook) liftRateLimit(rawURL string) {
	key := nostr.NormalizeURL(rawURL)
	b.mu.Lock()
	if h, ok := b.rate[key]; ok {
		h.lifted = true
		b.rate[key] = h
	}
	b.mu.Unlock()
}

// relayHeld: url is refused (24 h), rate-limited now or on the Never Connect list. The skip check for
// code that dials a relay outside a gated pool (negentropy, import lanes,
// outbox picks); a plain unreachable hold is left to the pool gate.
func relayHeld(rawURL string) bool {
	return neverConnect.blocks(rawURL) || relayBanned(rawURL) || relayStatuses.rateLimitLeft(nostr.NormalizeURL(rawURL)) > 0
}

// blocked: nil when url may be dialled now, else why not. Checked by every
// engine pool dial (relay_pool.go) and by the NIP-11 cache.
func (b *relayStatusBook) blocked(rawURL string) error {
	key := nostr.NormalizeURL(rawURL)
	if err := neverConnect.dialErr(rawURL); err != nil {
		return err
	}
	if relayBanned(key) {
		return fmt.Errorf("%s refused us, skipped for 24 h", key)
	}
	if left := b.rateLimitLeft(key); left > 0 {
		return fmt.Errorf("%s rate-limited us, next dial in %s", key, left.Round(time.Second))
	}
	return unreachableGateErr(key)
}

// dialFailed sorts a failed dial into the hold it earns.
func (b *relayStatusBook) dialFailed(rawURL string, err error) {
	key := nostr.NormalizeURL(rawURL)
	b.noteError(key, err)
	switch {
	case isRateLimitAnswer(err):
		b.rateLimited(key)
	case isRelayRefusal(err):
		noteRelayRefusal(key, err)
	default:
		relayUnreachable.failed(key)
	}
}

// dialOK records a dial that got through and clears its unreachable hold.
// A rate-limit ladder stays: a relay that 429s again right after keeps
// climbing it.
func (b *relayStatusBook) dialOK(rawURL string) {
	key := nostr.NormalizeURL(rawURL)
	relayUnreachable.reached(key)
	b.mu.Lock()
	s := b.seen[key]
	s.lastOK = b.now()
	b.seen[key] = s
	b.trimLocked()
	b.mu.Unlock()
}

// noteClosed reads a CLOSED (or NOTICE) reason from url. A rate-limit
// answer holds the relay; anything else ("blocked:", "restricted:",
// "auth-required:") is about that one filter, not the relay. Reports
// whether it held the relay, so a caller can re-plan.
func (b *relayStatusBook) noteClosed(rawURL, reason string) bool {
	if !isRateLimitReason(reason) {
		return false
	}
	b.noteRateLimit(rawURL, errors.New(reason))
	return true
}

// noteRateLimit holds url for a rate-limit answer it sent outside a pool
// dial (noteRelayAnswer).
func (b *relayStatusBook) noteRateLimit(rawURL string, err error) {
	key := nostr.NormalizeURL(rawURL)
	b.noteError(key, err)
	b.rateLimited(key)
}

func (b *relayStatusBook) rateLimited(key string) {
	b.mu.Lock()
	now := b.now()
	h := b.rate[key]
	if now.Sub(h.at) > rateLimitForgetAfter {
		h.strikes = 0
	}
	h.strikes++
	h.at = now
	h.lifted = false
	b.rate[key] = h
	hold := rateLimitHoldFor(h.strikes)
	b.mu.Unlock()
	slog.Warn("relay rate-limited us, holding it", "relay", seedHost(key), "hold", hold, "strikes", h.strikes)
}

func (b *relayStatusBook) noteError(key string, err error) {
	if err == nil {
		return
	}
	b.mu.Lock()
	s := b.seen[key]
	s.lastErr = withoutSeedPath(err.Error(), key)
	s.lastErrAt = b.now()
	b.seen[key] = s
	b.trimLocked()
	b.mu.Unlock()
}

// trimLocked keeps seen under statusBookMaxEntries, dropping the relays
// heard from longest ago, and forgets rate holds past their forget window.
func (b *relayStatusBook) trimLocked() {
	now := b.now()
	for k, h := range b.rate {
		if now.Sub(h.at) > rateLimitForgetAfter {
			delete(b.rate, k)
		}
	}
	if len(b.seen) <= statusBookMaxEntries {
		return
	}
	type aged struct {
		key string
		at  time.Time
	}
	all := make([]aged, 0, len(b.seen))
	for k, s := range b.seen {
		all = append(all, aged{k, maxTime(s.lastOK, s.lastErrAt)})
	}
	sort.Slice(all, func(i, j int) bool { return all[i].at.Before(all[j].at) })
	for _, a := range all[:len(all)-statusBookMaxEntries] {
		delete(b.seen, a.key)
	}
}

// status is url's line in the book.
func (b *relayStatusBook) status(rawURL string) relayStatus {
	key := nostr.NormalizeURL(rawURL)
	out := relayStatus{URL: key, State: relayStateUnknown}
	b.mu.Lock()
	s := b.seen[key]
	b.mu.Unlock()
	if !s.lastOK.IsZero() {
		out.LastOK = s.lastOK.Unix()
		out.State = relayStateOK
	}
	if !s.lastErrAt.IsZero() {
		out.LastError, out.LastErrorAt = s.lastErr, s.lastErrAt.Unix()
	}
	now := b.now()
	switch {
	case relayBanned(key):
		out.State = relayStateRefused
		if v, ok := relayBans.Load(key); ok {
			out.HeldUntil = v.(time.Time).Add(relayBanTTL).Unix()
		}
	case b.rateLimitLeft(key) > 0:
		out.State = relayStateRateLimited
		out.HeldUntil = now.Add(b.rateLimitLeft(key)).Unix()
	case relayUnreachable.remaining(key) > 0:
		out.State = relayStateUnreachable
		out.HeldUntil = now.Add(relayUnreachable.remaining(key)).Unix()
	}
	return out
}

// snapshot is every relay the book knows, sorted by URL.
func (b *relayStatusBook) snapshot() []relayStatus {
	b.mu.Lock()
	keys := make([]string, 0, len(b.seen)+len(b.rate))
	for k := range b.seen {
		keys = append(keys, k)
	}
	for k := range b.rate {
		if _, ok := b.seen[k]; !ok {
			keys = append(keys, k)
		}
	}
	b.mu.Unlock()
	sort.Strings(keys)
	out := make([]relayStatus, 0, len(keys))
	for _, k := range keys {
		out = append(out, b.status(k))
	}
	return out
}

// isRateLimitAnswer: the relay said "slow down" (HTTP 429 on the upgrade or
// a rate-limit reason), as opposed to "go away" (isRelayRefusal).
func isRateLimitAnswer(err error) bool {
	if err == nil {
		return false
	}
	var hs *nostr.HandshakeStatusError
	if errors.As(err, &hs) {
		return hs.StatusCode == http.StatusTooManyRequests
	}
	return isRateLimitReason(err.Error())
}

func isRateLimitReason(reason string) bool {
	msg := strings.ToLower(reason)
	return strings.HasPrefix(msg, "rate-limited") || strings.Contains(msg, "rate-limited:") ||
		strings.Contains(msg, "too many requests")
}

func maxTime(a, b time.Time) time.Time {
	if a.After(b) {
		return a
	}
	return b
}
