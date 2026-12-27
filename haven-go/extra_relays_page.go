package main

import (
	"slices"
	"sort"

	"github.com/nbd-wtf/go-nostr"
)

// Where the next page of older messages starts, the rule of the web app's
// dm-page-end.js. A relay sends a page newest first, but one that arrives live
// meanwhile (before EOSE) comes in between, and a private message is dated up
// to two days back or whatever its sender likes. Taking the oldest date of the
// page as its end skipped everything between that one and the page's real end.

// extraOverlap: one in this many of a page is asked for again, since a live one
// right before EOSE looks like the page's last.
const extraOverlap = 10

// extraOverlapMin: and at least this many, but no more than half of the page.
const extraOverlapMin = 5

// extraInOrder is the dates of evs that are in the page's order, oldest first:
// the longest run, as they came, that never gets newer.
func extraInOrder(evs []*nostr.Event) []int64 {
	var ends []int // ends[k]: the event ending the best run of k+1
	before := make([]int, len(evs))
	for i, ev := range evs {
		k := sort.Search(len(ends), func(k int) bool { return evs[ends[k]].CreatedAt < ev.CreatedAt })
		before[i] = -1
		if k > 0 {
			before[i] = ends[k-1]
		}
		ends = append(ends[:k], append([]int{i}, ends[min(k+1, len(ends)):]...)...)
	}
	var run []int64
	if len(ends) > 0 {
		for i := ends[len(ends)-1]; i >= 0; i = before[i] {
			run = append(run, int64(evs[i].CreatedAt))
		}
	}
	return run
}

// extraPageEnd is how far down evs surely reach. Without overlap it is the last
// of those in order.
func extraPageEnd(evs []*nostr.Event, overlap bool) int64 {
	dates := extraInOrder(evs)
	if len(dates)*2 < len(evs) { // in no order at all: its own dates, then
		dates = dates[:0]
		for _, ev := range evs {
			dates = append(dates, int64(ev.CreatedAt))
		}
		slices.Sort(dates)
	}
	if overlap {
		again := max(len(evs)/extraOverlap, extraOverlapMin)
		return dates[min(again, (len(dates)-1)/2)] // a small page still gets on
	}
	return dates[0]
}

// extraPaging is where a read of one kind, from the newest down, has got to.
type extraPaging struct {
	until   int64 // this page's; 0: the newest
	seen    map[string]bool
	largest int // the most in one page
}

// next takes in a page that isn't empty and moves until to where the next one
// starts, always further back. False when there is no more.
func (p *extraPaging) next(page []*nostr.Event) bool {
	fresh := false
	for _, ev := range page {
		fresh = fresh || !p.seen[ev.ID]
		p.seen[ev.ID] = true
	}
	end := extraPageEnd(page, fresh)
	if !fresh && len(page) < p.largest && end >= p.until {
		return false // it has room for more, so there is no more
	}
	p.largest = max(p.largest, len(page))
	if p.until > 0 {
		end = min(end, p.until-1) // when one second filled the page: go past it
	}
	p.until = end
	return end > 0
}
