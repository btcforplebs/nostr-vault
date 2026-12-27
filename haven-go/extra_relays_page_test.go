package main

import (
	"cmp"
	"fmt"
	"math/rand/v2"
	"slices"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// oneAccountRead is a check of one relay for one account with n wraps a day
// apart, ten to a page.
func oneAccountRead(t *testing.T, n int) (dmFixture, *extraRelays, *extraFake, []*nostr.Event) {
	t.Helper()
	f, x, _ := extraFixture(t)
	delete(config.WhitelistedPubKeys, f.b)
	var wraps []*nostr.Event
	for i := range n {
		wraps = append(wraps, extraWrap(t, f.a, nostr.Now()-100-nostr.Timestamp(i)*day))
	}
	relay := newExtraFake(t, 10, wraps...)
	x.wellKnown = []string{relay.url}
	return f, x, relay, wraps
}

func wantAllRead(t *testing.T, f dmFixture, x *extraRelays, relay *extraFake, evs []*nostr.Event) {
	t.Helper()
	lost := 0
	for _, ev := range evs {
		db := chatDB
		if ev.Kind == nostr.KindEncryptedDirectMessage {
			db = inboxDB
		}
		if !stores(t, db, ev) {
			lost++
		}
	}
	if lost > 0 || placeOf(x, relay.url, f.a).At == 0 {
		t.Errorf("%d of %d never came, its place: %+v", lost, len(evs), placeOf(x, relay.url, f.a))
	}
	if n := len(relay.asked()); n > 40 {
		t.Errorf("asked %d times", n)
	}
}

func TestALiveMessageDoesNotEndAnExtraPage(t *testing.T) {
	for name, tc := range map[string]struct {
		page, at int
		date     nostr.Timestamp
	}{
		"page 1, in the middle":   {1, 5, nostr.Now() - 55*day},
		"page 2, in the middle":   {2, 5, nostr.Now() - 55*day},
		"page 1, before EOSE":     {1, 10, nostr.Now() - 55*day},
		"page 2, before EOSE":     {2, 10, nostr.Now() - 55*day},
		"page 1, first":           {1, 0, nostr.Now() - 55*day},
		"a forged date":           {1, 5, 1},
		"a forged date, the last": {1, 10, 1},
		"dated now, the last":     {1, 10, nostr.Now()},
	} {
		t.Run(name, func(t *testing.T) {
			f, x, relay, wraps := oneAccountRead(t, 60)
			late := extraWrap(t, f.a, tc.date)
			relay.live = func(n int, page []*nostr.Event) []*nostr.Event {
				if n == tc.page {
					return slices.Insert(page, min(tc.at, len(page)), late)
				}
				return page
			}
			x.check(f.ctx)
			wantAllRead(t, f, x, relay, append(wraps, late))
		})
	}
}

func TestAnExtraRelayWithALimitPerKind(t *testing.T) {
	for name, tc := range map[string]struct {
		wraps, old  int // how many of each
		apart       nostr.Timestamp
		limit4, all int
	}{
		"the same":            {60, 20, 20 * day, 10, 10},
		"only one kind 4":     {60, 1, day, 10, 10},
		"different":           {300, 100, 5 * day, 40, 100},
		"different, close by": {300, 100, 3600, 40, 100},
		"more for kind 4":     {60, 200, day, 100, 10},
	} {
		t.Run(name, func(t *testing.T) {
			f, x, relay, all := oneAccountRead(t, tc.wraps)
			for i := range tc.old {
				all = append(all, dm(t, f.aSK, f.a, nostr.Now()-100-nostr.Timestamp(i)*tc.apart, "x"))
			}
			relay.perKind = map[int]int{nostr.KindEncryptedDirectMessage: tc.limit4, nostr.KindGiftWrap: tc.all}
			relay.add(all[tc.wraps:]...)
			x.check(f.ctx)
			wantAllRead(t, f, x, relay, all)
		})
	}
}

// More of them than are asked for twice, among the others.
func TestSeveralLiveMessagesInAnExtraPage(t *testing.T) {
	f, x, relay, wraps := oneAccountRead(t, 60)
	late := []*nostr.Event{extraWrap(t, f.a, nostr.Now()-50*day), extraWrap(t, f.a, nostr.Now()-55*day), extraWrap(t, f.a, nostr.Now()-52*day)}
	relay.live = func(n int, page []*nostr.Event) []*nostr.Event {
		if n == 1 {
			return slices.Insert(page, 4, late...)
		}
		return page
	}
	x.check(f.ctx)
	wantAllRead(t, f, x, relay, append(wraps, late...))
}

func TestAnExtraRelayThatSendsTheSamePageAgain(t *testing.T) {
	f, x, relay, wraps := oneAccountRead(t, 60)
	relay.live = func(int, []*nostr.Event) []*nostr.Event { return wraps[:10] }
	x.check(f.ctx)
	wantAllRead(t, f, x, relay, wraps[:10])
}

func TestAnExtraRelayWithAFullSecond(t *testing.T) {
	f, x, relay, all := oneAccountRead(t, 30)
	for range 10 { // as many as fit a page
		all = append(all, extraWrap(t, f.a, all[12].CreatedAt-1))
	}
	relay.add(all[30:]...)
	x.check(f.ctx)
	wantAllRead(t, f, x, relay, all)
}

func TestAnOldExtraMarkIsReadAgainOnce(t *testing.T) {
	now := time.Now().Unix()
	for name, old := range map[string]extraRelayRead{
		"read to the end": {Through: now - 60, At: now - 60},
		"stopped partway": {Top: now - 60, Until: now - 50*86400},
	} {
		t.Run(name, func(t *testing.T) {
			f, x, relay, wraps := oneAccountRead(t, 60)
			x.state.data.Reads = map[string]extraRelayRead{relay.url + "|" + f.a: old} // before each kind had its own
			x.state.save()
			x.state = openExtraRelayState(x.state.fs, extraRelaysFile)
			x.check(f.ctx)
			wantAllRead(t, f, x, relay, wraps)
			if len(x.state.data.Reads) != 2 {
				t.Errorf("places saved: %v, want one per kind", x.state.data.Reads)
			}

			x.state = openExtraRelayState(x.state.fs, extraRelaysFile)
			asked := len(relay.asked())
			later(x, relay.url, f.a)
			x.check(f.ctx)
			again := relay.asked()[asked:]
			if len(again) == 0 || again[0].Since == nil {
				t.Errorf("read from the top a second time: %v", again)
			}
		})
	}
}

// pageAll reads evs, limit to a page, as window does. live is put in a page
// after its first few, once.
func pageAll(evs []*nostr.Event, limit int, live ...*nostr.Event) (lost, asks int) {
	evs = slices.Clone(evs)
	slices.SortStableFunc(evs, func(a, b *nostr.Event) int { return cmp.Compare(b.CreatedAt, a.CreatedAt) })
	p := extraPaging{seen: map[string]bool{}}
	for asks < 10_000 {
		asks++
		var page []*nostr.Event
		for _, ev := range evs {
			if len(page) < limit && (p.until == 0 || int64(ev.CreatedAt) <= p.until) {
				page = append(page, ev)
			}
		}
		if asks <= len(live) {
			page = slices.Insert(page, len(page)/2, live[asks-1])
		}
		if len(page) == 0 || !p.next(page) {
			break
		}
	}
	for _, ev := range evs {
		if !p.seen[ev.ID] {
			lost++
		}
	}
	return lost, asks
}

// Tron's cases for web #4439 (tron-4439f.test.mjs), each kind by itself.
func TestExtraPagingLosesNothing(t *testing.T) {
	now, n := nostr.Timestamp(1_800_000_000), 0
	at := func(when nostr.Timestamp) *nostr.Event {
		n++
		return &nostr.Event{ID: fmt.Sprint(n), CreatedAt: when}
	}
	row := func(count int, step nostr.Timestamp) (evs []*nostr.Event) {
		for i := range count {
			evs = append(evs, at(now-10-nostr.Timestamp(i)*step))
		}
		return evs
	}
	for _, tc := range []struct {
		count int
		step  nostr.Timestamp
		limit int
	}{{300, day, 100}, {600, 60, 40}, {600, 60, 100}, {300, day, 40}, {1500, 12 * 3600, 500}, {1500, 300, 200}, {600, 60, 50}, {5000, 3600, 500}, {100, 50 * 3600, 500}} {
		if lost, asks := pageAll(row(tc.count, tc.step), tc.limit); lost > 0 || asks > 2*tc.count/tc.limit+3 {
			t.Errorf("%+v: %d lost, %d asks", tc, lost, asks)
		}
	}
	r := rand.New(rand.NewPCG(99, 1))
	for range 300 {
		var evs []*nostr.Event
		span := int64(day) * int64(1+r.IntN(200)) / 5
		for range r.IntN(900) {
			evs = append(evs, at(now-10-nostr.Timestamp(r.Int64N(span))))
		}
		limit := 50 + r.IntN(450)
		live := []*nostr.Event{at(now - nostr.Timestamp(r.Int64N(span*2))), at(1), at(now)}
		if lost, asks := pageAll(evs, limit, live...); lost > 0 || asks > 2*len(evs)/limit+5 {
			t.Errorf("%d within %d s, %d to a page: %d lost, %d asks", len(evs), span, limit, lost, asks)
		}
	}
}

// Only what is asked for twice came: a relay may cut a page shorter than its
// last one, so that alone is not the end.
func TestAShortExtraPageIsNotTheEnd(t *testing.T) {
	var page []*nostr.Event
	for i := range 100 {
		page = append(page, &nostr.Event{ID: fmt.Sprint(i), CreatedAt: nostr.Timestamp(1000 - i)})
	}
	p := extraPaging{seen: map[string]bool{}}
	if !p.next(page) || p.until != 911 {
		t.Fatalf("after the first page it goes on from %d, want 911", p.until)
	}
	if !p.next(page[89:]) || p.until != 901 {
		t.Fatalf("after a short one it goes on from %d, want 901", p.until)
	}
	if p.next(page[99:]) {
		t.Fatal("nothing behind the last one, and it did not end")
	}
}

// As many as a small page asks for again.
func TestLiveMessagesRightBeforeTheEndOfASmallExtraPage(t *testing.T) {
	for _, n := range []int{2, 5} {
		f, x, relay, wraps := oneAccountRead(t, 60)
		var late []*nostr.Event
		for i := range n {
			late = append(late, extraWrap(t, f.a, nostr.Now()-nostr.Timestamp(50+i)*day))
		}
		relay.live = func(ask int, page []*nostr.Event) []*nostr.Event {
			if ask == 1 {
				return append(page, late...)
			}
			return page
		}
		x.check(f.ctx)
		wantAllRead(t, f, x, relay, append(wraps, late...))
	}
}

func TestAnExtraRelayThatRefusesOnlyTheWraps(t *testing.T) {
	for reason, kinds := range map[string]int{
		"blocked: no gift wraps": 2, "auth-required: gift wraps are private": 2, "rate-limited: slow down": 1,
	} {
		t.Run(reason, func(t *testing.T) {
			f, x, relay, _ := oneAccountRead(t, 0)
			old := dm(t, f.aSK, f.a, nostr.Now()-90*day, "x")
			relay.add(old)
			relay.page = func(n int) string {
				if n == 1 {
					return reason
				}
				return ""
			}
			x.check(f.ctx)
			if got := stores(t, inboxDB, old); got != (kinds == 2) {
				t.Errorf("the kind 4 arrived: %v", got)
			}
			if x.state.read(relay.url, f.a, nostr.KindGiftWrap).At != 0 {
				t.Error("the wraps count as read")
			}
			if n := len(relay.asked()); kinds == 1 && n != 1 {
				t.Errorf("asked %d times after a rate limit", n)
			}
		})
	}
}
