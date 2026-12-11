package main

import (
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
