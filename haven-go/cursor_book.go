package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"slices"
	"sync"

	"github.com/nbd-wtf/go-nostr"
)

// CursorBook (lane E3): one scroll-back point per (relay, filter chunk), the
// one generic replacement for the Following, profile and thread cursors the
// apps each kept (#3465/66/67, #3488/89/3502). Rules: vectors.json
// "planner.cursor":
//
//   - a page shorter than its limit, or empty, means that key is done;
//   - a full page (the relay's cap) moves until to that page's own oldest
//     created_at, inclusive (ids are deduped by the caller);
//   - a full page all from one second steps to oldest-1, or it loops;
//   - one key's page never moves another key.

// cursorPage is what one REQ page brought back for one key.
type cursorPage struct {
	Count         int
	Oldest        nostr.Timestamp // meaningless when Count == 0
	AllSameSecond bool
}

// nextCursor is the cursor rule for one page: whether the key is done and
// its until for the next page (unchanged when done).
func nextCursor(limit int, until *nostr.Timestamp, page cursorPage) (done bool, next *nostr.Timestamp) {
	if page.Count == 0 || page.Count < limit {
		return true, until
	}
	u := page.Oldest
	if page.AllSameSecond {
		u--
	}
	return false, &u
}

type cursorState struct {
	until *nostr.Timestamp
	done  bool
}

type cursorBook struct {
	mu sync.Mutex
	m  map[string]cursorState
}

func newCursorBook() *cursorBook { return &cursorBook{m: map[string]cursorState{}} }

// cursorKey names one (relay, filter chunk).
func cursorKey(relay, chunk string) string { return relay + "|" + chunk }

// filterChunkID names a filter chunk by its shape, until and limit left
// out, so the same chunk asked again finds its cursor.
func filterChunkID(f nostr.Filter) string {
	f.Until, f.Limit, f.Since = nil, 0, nil
	f.Authors = slices.Sorted(slices.Values(f.Authors))
	raw, _ := json.Marshal(f)
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:8])
}

// get returns key's cursor: its until (nil = from now) and whether it is done.
func (b *cursorBook) get(key string) (*nostr.Timestamp, bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	s := b.m[key]
	return s.until, s.done
}

// set puts key's until, for a book a caller starts from a known point.
func (b *cursorBook) set(key string, until *nostr.Timestamp) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.m[key] = cursorState{until: until}
}

// apply moves key by one page and returns its new state.
func (b *cursorBook) apply(key string, limit int, page cursorPage) (done bool, until *nostr.Timestamp) {
	b.mu.Lock()
	defer b.mu.Unlock()
	s := b.m[key]
	s.done, s.until = nextCursor(limit, s.until, page)
	b.m[key] = s
	return s.done, s.until
}

// reset forgets every cursor (a new scroll from the top).
func (b *cursorBook) reset() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.m = map[string]cursorState{}
}

// pageOf sums up evs for nextCursor.
func pageOf(evs []*nostr.Event) cursorPage {
	p := cursorPage{Count: len(evs)}
	if len(evs) == 0 {
		return p
	}
	p.Oldest = evs[0].CreatedAt
	newest := evs[0].CreatedAt
	for _, ev := range evs[1:] {
		p.Oldest = min(p.Oldest, ev.CreatedAt)
		newest = max(newest, ev.CreatedAt)
	}
	p.AllSameSecond = p.Oldest == newest
	return p
}
