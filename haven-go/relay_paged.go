package main

import (
	"context"
	"slices"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// plannedPaged is fetchPaged through the Planner (lane E3 follow-up): each
// relay's filters are paged newest first, every filter chunk of 100 authors
// from its own cursor (CursorBook rule, nextCursor), and each page of a relay
// goes out as ONE REQ carrying all its still-open filters (the feed sync used
// to send the rare and the common filter as two REQs, page after page).
//
// Per relay and filter the outcome says what fetchPaged's windowResult did:
// Silent (the first page brought nothing and no EOSE), Short (stopped with
// notes still coming: went quiet mid-way, or hit maxPages or the filter's
// deadline), Cut (ctx ended first). keep gets each note once, whichever relay
// sent it first, one call at a time. Notes are checked (id and signature) by
// the Planner.

// pagedAsk is one filter for one relay; For, when set, stops paging it that
// long after its relay's paging starts (counted Short) without stopping the
// relay's other filters. Each relay gets its own For from when its worker
// starts, not from when the queue was built (Tron, #3522 must-fix 1).
type pagedAsk struct {
	Filter nostr.Filter
	For    time.Duration
}

// pagedOutcome is how one (relay, filter) read ended.
type pagedOutcome struct {
	Silent, Short, Cut bool
	Sent               int // notes it sent that passed the check
}

// window turns o into the windowResult shape callers of fetchPaged read
// (feedRareRound.read, stepShortStreaks).
func (o pagedOutcome) window(url string) windowResult {
	var w windowResult
	if o.Silent {
		w.Silent = []string{url}
	}
	if o.Short {
		w.Short = []string{url}
	}
	if o.Cut {
		w.Cut = []string{url}
	}
	return w
}

// pagedKey is one filter chunk's cursor on one relay.
type pagedKey struct {
	filter   int // index into the relay's asks
	f        nostr.Filter
	deadline time.Time
	mine     map[string]bool // ids this key has had, which decides its paging
	stepped  bool            // the last page brought nothing new; until stepped back a second
	pages    int
}

// plannedPaged reads asks; workers is how many relays are paged at once
// (0: all of them).
func plannedPaged(ctx context.Context, asks map[string][]pagedAsk, maxPages, workers int, keep func(*nostr.Event)) map[string][]pagedOutcome {
	var (
		mu   sync.Mutex
		seen = map[string]bool{}
		out  = map[string][]pagedOutcome{}
		wg   sync.WaitGroup
	)
	if workers <= 0 {
		workers = max(len(asks), 1)
	}
	slots := make(chan struct{}, workers)
	for _, url := range slices.Sorted(mapKeys(asks)) {
		warmRelayInfo(url)
		res := make([]pagedOutcome, len(asks[url]))
		out[url] = res
		wg.Add(1)
		go func(url string, list []pagedAsk, res []pagedOutcome) {
			defer wg.Done()
			select {
			case slots <- struct{}{}:
				defer func() { <-slots }()
			case <-ctx.Done():
				for i := range res {
					res[i].Cut = true
				}
				return
			}
			pageRelay(ctx, url, list, maxPages, res, func(ev *nostr.Event) {
				mu.Lock()
				defer mu.Unlock()
				if seen[ev.ID] {
					return
				}
				seen[ev.ID] = true
				keep(ev)
			})
		}(url, asks[url], res)
	}
	wg.Wait()
	return out
}

// pageRelay pages one relay's filters, one REQ per page, until each is done.
// res is written only here (one goroutine per relay).
func pageRelay(ctx context.Context, url string, list []pagedAsk, maxPages int, res []pagedOutcome, keep func(*nostr.Event)) {
	var keys []*pagedKey
	start := time.Now()
	for i, a := range list {
		var deadline time.Time
		if a.For > 0 {
			deadline = start.Add(a.For)
		}
		f := a.Filter
		f.Limit = importPageLimit
		if len(f.Authors) == 0 {
			keys = append(keys, &pagedKey{filter: i, f: f, deadline: deadline, mine: map[string]bool{}})
			continue
		}
		for chunk := range slices.Chunk(sortedUnique(f.Authors), plannerAuthorsPerFilter) {
			c := f
			c.Authors = chunk
			keys = append(keys, &pagedKey{filter: i, f: c, deadline: deadline, mine: map[string]bool{}})
		}
	}
	// answered: per filter, some chunk's page ended with EOSE or brought notes.
	answered := make([]bool, len(list))
	silent := make([]bool, len(list))
	for len(keys) > 0 {
		if ctx.Err() != nil {
			for _, k := range keys {
				res[k.filter].Cut = true
			}
			return
		}
		now := time.Now()
		var live []*pagedKey
		for _, k := range keys {
			switch {
			case k.pages == maxPages, !k.deadline.IsZero() && now.After(k.deadline):
				res[k.filter].Short = true
			default:
				live = append(live, k)
			}
		}
		keys = live
		if len(keys) == 0 {
			break
		}
		asks := make([]planAsk, len(keys))
		for i, k := range keys {
			asks[i] = planAsk{Relay: url, Filter: k.f}
		}
		answers := relayPlan.AskAllNow(ctx, asks) // one relay's whole page: no window to wait for
		live = keys[:0:0]
		for i, k := range keys {
			ans := answers[i]
			o := &res[k.filter]
			fresh := 0
			for _, ev := range ans.Events {
				o.Sent++
				if k.mine[ev.ID] {
					continue
				}
				k.mine[ev.ID] = true
				fresh++
				keep(ev)
			}
			first := k.pages == 0
			k.pages++
			if ans.EOSE || len(ans.Events) > 0 {
				answered[k.filter] = true
			}
			if ans.failed() {
				if ctx.Err() != nil {
					o.Cut = true
				} else if first && len(ans.Events) == 0 {
					silent[k.filter] = true
				} else {
					o.Short = true // went quiet with notes still coming
				}
				continue
			}
			page := pageOf(ans.Events)
			if ans.Page != nil {
				page = *ans.Page
			}
			done, next := nextCursor(k.f.Limit, k.f.Until, page)
			if done && page.Count > 0 && !relayCapAbove(url, page.Count) {
				// Short of our limit, but the relay may cap lower without
				// saying so (NIP-11): only an empty page proves the end, as
				// with fetchPaged. The sync loop moves its watermark on this.
				done, next = false, &page.Oldest
			}
			if done {
				continue
			}
			if fresh == 0 {
				// Nothing new: one step back past this second, then stop
				// (fetchPaged's stall rule).
				if k.stepped {
					continue
				}
				k.stepped = true
				n := *next - 1
				next = &n
			} else {
				k.stepped = false
			}
			if k.f.Since != nil && *next < *k.f.Since {
				continue
			}
			k.f.Until = next
			live = append(live, k)
		}
		keys = live
	}
	// Silent only when no chunk of the filter answered at all.
	for i := range res {
		if silent[i] && !answered[i] {
			res[i].Silent = true
		} else if silent[i] {
			res[i].Short = true // one chunk never answered: it may hold more
		}
	}
}

// relayCapAbove: url's NIP-11 states a max_limit above n, so a page of n is
// all it has.
func relayCapAbove(url string, n int) bool {
	info, ok := relayInfos.peek(url)
	return ok && info.Limitation != nil && info.Limitation.MaxLimit > n
}

// plannedPagedOne is plannedPaged for one filter on every relay, in fetchPaged's
// windowResult shape.
func plannedPagedOne(ctx context.Context, relays []string, f nostr.Filter, maxPages, workers int, keep func(*nostr.Event)) windowResult {
	asks := map[string][]pagedAsk{}
	for _, u := range relays {
		asks[u] = []pagedAsk{{Filter: f}}
	}
	w := windowResult{Sent: map[string]int{}}
	n := 0
	outs := plannedPaged(ctx, asks, maxPages, workers, func(ev *nostr.Event) { n++; keep(ev) })
	for _, u := range slices.Sorted(mapKeys(outs)) {
		o := outs[u][0]
		ow := o.window(u)
		w.Silent = append(w.Silent, ow.Silent...)
		w.Short = append(w.Short, ow.Short...)
		w.Cut = append(w.Cut, ow.Cut...)
		w.Sent[u] = o.Sent
	}
	w.Notes = n
	return w
}
