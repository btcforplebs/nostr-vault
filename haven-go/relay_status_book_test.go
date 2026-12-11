package main

import (
	"context"
	"errors"
	"net/http"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

func newTestStatusBook(now *time.Time) *relayStatusBook {
	b := newRelayStatusBook()
	b.now = func() time.Time { return *now }
	return b
}

func clearGlobalHolds(t *testing.T, urls ...string) {
	t.Cleanup(func() {
		for _, u := range urls {
			key := nostr.NormalizeURL(u)
			relayBans.Delete(key)
			relayUnreachable.reached(key)
		}
	})
}

func TestStatusBook429IsALadderNotADayBan(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	b := newTestStatusBook(&now)
	const r = "wss://busy.example"
	clearGlobalHolds(t, r)
	err429 := &nostr.HandshakeStatusError{StatusCode: http.StatusTooManyRequests, Err: errors.New("429")}

	b.dialFailed(r, err429)
	if relayBanned(r) {
		t.Fatal("a 429 must not be the 24 h ban")
	}
	if b.blocked(r) == nil || b.status(r).State != relayStateRateLimited {
		t.Fatalf("after one 429: blocked=%v state=%s", b.blocked(r), b.status(r).State)
	}
	for i, want := range []time.Duration{15 * time.Minute, 30 * time.Minute, time.Hour} {
		if i > 0 {
			b.dialFailed(r, err429)
		}
		if got := b.rateLimitLeft(nostr.NormalizeURL(r)); got != want {
			t.Fatalf("strike %d: hold %s, want %s", i+1, got, want)
		}
	}
	for range 20 {
		b.dialFailed(r, err429)
	}
	if got := b.rateLimitLeft(nostr.NormalizeURL(r)); got != rateLimitMaxHold {
		t.Fatalf("cap: %s", got)
	}
	now = now.Add(rateLimitMaxHold)
	if err := b.blocked(r); err != nil {
		t.Fatalf("hold over: %v", err)
	}
	// Quiet for the forget window: the next 429 starts at the bottom again.
	now = now.Add(rateLimitForgetAfter)
	b.dialFailed(r, err429)
	if got := b.rateLimitLeft(nostr.NormalizeURL(r)); got != rateLimitFirstHold {
		t.Fatalf("after forget: %s", got)
	}
}

func TestStatusBookSortsDialFailures(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	b := newTestStatusBook(&now)
	const refused, dead = "wss://refuses.example", "wss://dead.example"
	clearGlobalHolds(t, refused, dead)

	b.dialFailed(refused, &nostr.HandshakeStatusError{StatusCode: http.StatusForbidden, Err: errors.New("403")})
	if !relayBanned(refused) || b.status(refused).State != relayStateRefused {
		t.Fatalf("403: banned=%v state=%s", relayBanned(refused), b.status(refused).State)
	}
	b.dialFailed(dead, errors.New("dial tcp: i/o timeout"))
	if b.status(dead).State != relayStateUnreachable || b.blocked(dead) == nil {
		t.Fatalf("timeout: state=%s", b.status(dead).State)
	}
	if st := b.status(dead); st.LastError == "" || st.LastErrorAt != now.Unix() {
		t.Fatalf("last error not kept: %+v", st)
	}
	b.dialOK(dead)
	if st := b.status(dead); st.State != relayStateOK || b.blocked(dead) != nil || st.LastOK != now.Unix() {
		t.Fatalf("after a dial got through: %+v blocked=%v", st, b.blocked(dead))
	}
}

func TestStatusBookClosedReasons(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	b := newTestStatusBook(&now)
	const r = "wss://closes.example"
	clearGlobalHolds(t, r)
	for _, reason := range []string{"blocked: too many query results", "auth-required: sign in", "restricted: members only", ""} {
		if b.noteClosed(r, reason) {
			t.Fatalf("%q held the relay; it is about the filter", reason)
		}
	}
	if b.blocked(r) != nil {
		t.Fatal("filter-level CLOSED held the relay")
	}
	if !b.noteClosed(r, "rate-limited: slow down") || b.blocked(r) == nil {
		t.Fatal("rate-limited CLOSED must hold the relay")
	}
	if got := b.snapshot(); len(got) != 1 || got[0].URL != nostr.NormalizeURL(r) || got[0].State != relayStateRateLimited {
		t.Fatalf("snapshot = %+v", got)
	}
}

func TestStatusBookStaysBounded(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	b := newTestStatusBook(&now)
	for i := range statusBookMaxEntries + 10 {
		now = now.Add(time.Second)
		b.seen[nostr.NormalizeURL("wss://r"+time.Duration(i).String()+".example")] = statusSeen{lastOK: now}
	}
	b.dialOK("wss://last.example")
	if len(b.seen) > statusBookMaxEntries {
		t.Fatalf("seen = %d", len(b.seen))
	}
	if _, ok := b.seen["wss://last.example"]; !ok {
		t.Fatal("newest entry trimmed")
	}
}

// resetForTest forgets every rate hold and seen line (tests share the global book).
func (b *relayStatusBook) resetForTest() {
	b.mu.Lock()
	b.rate = map[string]rateLimitHold{}
	b.seen = map[string]statusSeen{}
	b.mu.Unlock()
}

// A 429 on a pool dial during an import still gets the import's one retry
// (Tidy item 7), the retry lifts the hold, and a second 429 stands and climbs
// the ladder (Tron, #3507 must-fix 1).
func TestImportRetriesARelayRateLimitedOnAPoolDial(t *testing.T) {
	resetImportRetries(t)
	resetRelayBans(t)
	prevBackoff := importRefusalBackoff
	importRefusalBackoff = 10 * time.Millisecond
	t.Cleanup(func() { importRefusalBackoff = prevBackoff })
	const u = "wss://slow.example"
	err429 := &nostr.HandshakeStatusError{StatusCode: http.StatusTooManyRequests, Err: errors.New("429")}

	beginImportRefusalRetries()
	relayStatuses.dialFailed(u, err429)
	if relayBanned(u) || !relayHeld(u) {
		t.Fatalf("after a 429: banned=%v held=%v, want held on the ladder only", relayBanned(u), relayHeld(u))
	}
	if !importRetryAfterRefusal(context.Background(), u) {
		t.Fatal("a 429 during the import got no retry")
	}
	if relayHeld(u) || relayStatuses.blocked(u) != nil {
		t.Fatalf("the retry did not lift the rate hold: %v", relayStatuses.blocked(u))
	}
	relayStatuses.dialFailed(u, err429)
	if importRetryAfterRefusal(context.Background(), u) {
		t.Fatal("a second 429 got a second retry")
	}
	if left := relayStatuses.rateLimitLeft(nostr.NormalizeURL(u)); left <= rateLimitFirstHold {
		t.Fatalf("second 429 held %s, want the ladder's second step (strikes kept through the lift)", left)
	}
}

// A rate-limit answer outside a pool dial (negentropy NEG-ERR, CLOSED) goes on
// the ladder too, never the 24 h ban (Tron, #3507 must-fix 2).
func TestRateLimitAnswersOutsideTheDialAreNotADayBan(t *testing.T) {
	resetRelayBans(t)
	for _, err := range []error{
		errors.New("rate-limited: slow down"),
		errors.New("negentropy refused: rate-limited: slow down"),
		errors.New("CLOSED: too many requests"),
	} {
		const u = "wss://neg.example"
		relayStatuses.resetForTest()
		noteRelayAnswer(u, err)
		if relayBanned(u) {
			t.Fatalf("%v banned the relay for 24 h", err)
		}
		if left := relayStatuses.rateLimitLeft(nostr.NormalizeURL(u)); left <= rateLimitFirstHold-time.Minute || left > rateLimitFirstHold {
			t.Fatalf("%v: held %s, want %s", err, left, rateLimitFirstHold)
		}
	}
	noteRelayAnswer("wss://ban.example", errors.New("closed: you are banned"))
	if !relayBanned("wss://ban.example") {
		t.Fatal("a banned answer must still ban")
	}
	noteRelayAnswer("wss://filter.example", errors.New("blocked: too many query results"))
	if relayHeld("wss://filter.example") {
		t.Fatal("a filter-level answer held the relay")
	}
}
