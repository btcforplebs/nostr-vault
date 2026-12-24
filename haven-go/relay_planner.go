package main

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// Planner (lane E3): turns many asks into few REQs. Rules: vectors.json
// "planner.merge":
//
//   - a window opens on the first ask and closes plannerMergeWindow later;
//   - within a window, asks to the same relay whose filters match on every
//     field except authors are merged; the authors are sorted and cut into
//     chunks of plannerAuthorsPerFilter;
//   - each relay gets one REQ per window, its filters in the order they
//     first appeared.
//
// Each ask gets back the events of its relay's REQ that match its own
// filter, and how the REQ ended (EOSE, CLOSED, or an error). A CLOSED that
// says rate-limited holds the relay in the status book; the caller re-plans
// (routeReplan).

const (
	plannerMergeWindow      = 50 * time.Millisecond
	plannerAuthorsPerFilter = 100
)

// plannerReqTimeout is a REQ's idle wait: no new note and no EOSE for this
// long, the relay isn't answering. A variable for tests.
var plannerReqTimeout = 10 * time.Second

// relayAnswer is how one REQ to one relay ended.
type relayAnswer struct {
	Events []*nostr.Event
	EOSE   bool   // the relay said it sent everything it has
	Closed string // CLOSED reason, if it closed the REQ
	Err    error  // could not dial or subscribe
	// Page is this ask's cursor page (askPage); set by the planner.
	Page *cursorPage
}

// failed: the relay did not answer this REQ (no EOSE).
func (a relayAnswer) failed() bool { return !a.EOSE }

// planAsk is one caller's ask before merging.
type planAsk struct {
	Relay  string
	Filter nostr.Filter
	// By, when set, is when the asker stops waiting for this relay: its REQ
	// ends then with what came so far (EOSE false), so one slow relay can't
	// hold a page the app waits on. A merged REQ ends at the latest By of
	// its asks, and never earlier than one without a By would.
	By time.Time
}

// planReq is one REQ: a relay and its filters.
type planReq struct {
	Relay   string
	Filters nostr.Filters
}

// filterShape is f's identity for merging: every field but authors.
func filterShape(f nostr.Filter) string {
	f.Authors = nil
	raw, _ := json.Marshal(f)
	return string(raw)
}

// mergeAsks is the merge rule for one window's asks.
func mergeAsks(asks []planAsk) []planReq {
	type group struct {
		base    nostr.Filter
		authors []string
		noAuth  bool // a filter with no authors is kept as it is
	}
	var relays []string
	groups := map[string][]*group{}
	byShape := map[string]map[string]*group{}
	for _, a := range asks {
		if !slices.Contains(relays, a.Relay) {
			relays = append(relays, a.Relay)
			byShape[a.Relay] = map[string]*group{}
		}
		shape := filterShape(a.Filter)
		if len(a.Filter.Authors) == 0 {
			shape += "|noauthors"
		}
		g := byShape[a.Relay][shape]
		if g == nil {
			g = &group{base: a.Filter, noAuth: len(a.Filter.Authors) == 0}
			g.base.Authors = nil
			byShape[a.Relay][shape] = g
			groups[a.Relay] = append(groups[a.Relay], g)
		}
		g.authors = append(g.authors, a.Filter.Authors...)
	}
	out := make([]planReq, 0, len(relays))
	for _, r := range relays {
		req := planReq{Relay: r}
		for _, g := range groups[r] {
			if g.noAuth {
				req.Filters = append(req.Filters, g.base)
				continue
			}
			for chunk := range slices.Chunk(sortedUnique(g.authors), plannerAuthorsPerFilter) {
				f := g.base
				f.Authors = chunk
				req.Filters = append(req.Filters, f)
			}
		}
		out = append(out, req)
	}
	return out
}

type pendingAsk struct {
	ask  planAsk
	done chan relayAnswer
	ctx  context.Context // the caller's: when every ask of a REQ has given up, the REQ is closed
}

type relayPlanner struct {
	mu   sync.Mutex
	open []*pendingAsk // the window's asks; nil = no window open

	after func(time.Duration, func())
	exec  func(ctx context.Context, relay string, filters nostr.Filters) relayAnswer
	spawn func(func()) // runs one REQ (tests: in place)
}

func newRelayPlanner() *relayPlanner {
	return &relayPlanner{
		after: func(d time.Duration, f func()) { time.AfterFunc(d, f) },
		exec:  subscribeOnce,
		spawn: func(f func()) { go f() },
	}
}

// relayPlan is the engine's one planner.
var relayPlan = newRelayPlanner()

// Ask queues f for relay in the open window. The answer carries only the
// events that match f.
func (p *relayPlanner) Ask(relay string, f nostr.Filter) <-chan relayAnswer {
	return p.ask(context.Background(), planAsk{Relay: relay, Filter: f})
}

func (p *relayPlanner) ask(ctx context.Context, a planAsk) <-chan relayAnswer {
	pa := &pendingAsk{ask: a, done: make(chan relayAnswer, 1), ctx: ctx}
	p.mu.Lock()
	if p.open == nil {
		p.after(plannerMergeWindow, p.flush)
	}
	p.open = append(p.open, pa)
	p.mu.Unlock()
	return pa.done
}

// AskAll asks every (relay, filter) and waits for all the answers, keyed
// by index.
func (p *relayPlanner) AskAll(ctx context.Context, asks []planAsk) []relayAnswer {
	chans := make([]<-chan relayAnswer, len(asks))
	for i, a := range asks {
		chans[i] = p.ask(ctx, a)
	}
	out := make([]relayAnswer, len(asks))
	for i, ch := range chans {
		select {
		case out[i] = <-ch:
		case <-ctx.Done():
			out[i] = relayAnswer{Err: ctx.Err()}
		}
	}
	return out
}

// AskAllNow is AskAll without the merge window: for a caller whose asks
// are already all together (one relay's next page, plannedPaged), waiting
// plannerMergeWindow per page only adds time. They are merged among
// themselves by the same rule.
func (p *relayPlanner) AskAllNow(ctx context.Context, asks []planAsk) []relayAnswer {
	window := make([]*pendingAsk, len(asks))
	for i, a := range asks {
		window[i] = &pendingAsk{ask: a, done: make(chan relayAnswer, 1), ctx: ctx}
	}
	p.dispatch(window)
	out := make([]relayAnswer, len(asks))
	for i, pa := range window {
		select {
		case out[i] = <-pa.done:
		case <-ctx.Done():
			out[i] = relayAnswer{Err: ctx.Err()}
		}
	}
	return out
}

// flush closes the window and sends its REQs.
func (p *relayPlanner) flush() {
	p.mu.Lock()
	window := p.open
	p.open = nil
	p.mu.Unlock()
	p.dispatch(window)
}

// dispatch merges window's asks and sends their REQs.
func (p *relayPlanner) dispatch(window []*pendingAsk) {
	if len(window) == 0 {
		return
	}
	// Asks with a By and asks without one never share a REQ: a merged REQ
	// with a no-By ask would run past every By in it (Tron, #3525: a
	// loadThread ask in the same window held a page load to the idle wait).
	var withBy, noBy []*pendingAsk
	for _, pa := range window {
		if pa.ask.By.IsZero() {
			noBy = append(noBy, pa)
		} else {
			withBy = append(withBy, pa)
		}
	}
	for _, group := range [][]*pendingAsk{withBy, noBy} {
		asks := make([]planAsk, len(group))
		for i, pa := range group {
			asks[i] = pa.ask
		}
		for _, req := range mergeAsks(asks) {
			var mine []*pendingAsk
			for _, pa := range group {
				if pa.ask.Relay == req.Relay {
					mine = append(mine, pa)
				}
			}
			p.spawn(func() { p.send(req, mine) })
		}
	}
}

// send runs one REQ and hands each ask its share: the checked events (id and
// signature, verifiedRelayEvent) that match its own filter, its page, and
// how the REQ that carried its filter ended.
func (p *relayPlanner) send(req planReq, mine []*pendingAsk) {
	// A REQ may run up to importPageMax while new notes keep coming; the
	// idle wait (plannerReqTimeout, subscribeOnce) ends a quiet one. It is
	// closed early once every ask in it has stopped waiting (the caller's
	// ctx ended: Tron, #3522 should-fix 4).
	deadline := time.Now().Add(importPageMax)
	if by := reqBy(mine); !by.IsZero() && by.Before(deadline) {
		deadline = by
	}
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	var waiting atomic.Int64
	waiting.Store(int64(len(mine)))
	for _, pa := range mine {
		if pa.ctx == nil {
			continue
		}
		stop := context.AfterFunc(pa.ctx, func() {
			if waiting.Add(-1) == 0 {
				cancel()
			}
		})
		defer stop()
	}
	parts := p.execSplit(ctx, req.Relay, req.Filters)
	var evs []*nostr.Event
	seen := map[string]bool{}
	for _, part := range parts {
		for _, ev := range part.ans.Events {
			if ev != nil && !seen[ev.ID] && verifiedRelayEvent(ev) {
				seen[ev.ID] = true
				evs = append(evs, ev)
			}
		}
	}
	for _, pa := range mine {
		one := howEnded(pa.ask.Filter, parts)
		for _, ev := range evs {
			if pa.ask.Filter.Matches(ev) {
				one.Events = append(one.Events, ev)
			}
		}
		page := askPage(pa.ask.Filter, req.Filters, evs, one.Events)
		one.Page = &page
		pa.done <- one
	}
}

// reqBy is when a REQ for asks ends: the latest By among them, or zero
// (no deadline of its own) when any ask has none.
func reqBy(asks []*pendingAsk) time.Time {
	var by time.Time
	for _, pa := range asks {
		if pa.ask.By.IsZero() {
			return time.Time{}
		}
		if pa.ask.By.After(by) {
			by = pa.ask.By
		}
	}
	return by
}

// reqPart is one REQ of a split send and how it ended.
type reqPart struct {
	filters nostr.Filters
	ans     relayAnswer
}

// howEnded is how the REQs carrying ask's filter ended: EOSE only when each
// of them sent it. A REQ of the split that carried none of it (refused, say,
// for too many subscriptions) doesn't fail it (Tron, #3522 must-fix 2).
func howEnded(ask nostr.Filter, parts []reqPart) relayAnswer {
	shape := filterShape(ask)
	out := relayAnswer{EOSE: true}
	carried := false
	for _, part := range parts {
		mine := false
		for _, f := range part.filters {
			if filterShape(f) == shape && sharesAuthor(f.Authors, ask.Authors) {
				mine = true
				break
			}
		}
		if !mine {
			continue
		}
		carried = true
		out.EOSE = out.EOSE && part.ans.EOSE
		if part.ans.Closed != "" {
			out.Closed = part.ans.Closed
		}
		if part.ans.Err != nil {
			out.Err = part.ans.Err
		}
	}
	if !carried {
		// Not traceable to one REQ: it ended as the whole send did.
		for _, part := range parts {
			out.EOSE = out.EOSE && part.ans.EOSE
			if part.ans.Closed != "" {
				out.Closed = part.ans.Closed
			}
			if part.ans.Err != nil {
				out.Err = part.ans.Err
			}
		}
	}
	return out
}

// askPage is one ask's page in a merged REQ. Its own events alone can look
// short when the merged filter that carried it came back full (the relay's
// one capped page shared out between asks): then the ask is not done, and
// its next until is where that full filter stopped (Tron, #3516 must-fix 1).
// Of several full filters, the newest stop wins, so nothing is skipped.
func askPage(ask nostr.Filter, sent nostr.Filters, all, own []*nostr.Event) cursorPage {
	page := pageOf(own)
	var stop *nostr.Timestamp
	note := func(pg cursorPage) {
		u := pg.Oldest
		if pg.AllSameSecond {
			u--
		}
		if stop == nil || u > *stop {
			stop = &u
		}
	}
	if ask.Limit > 0 && page.Count >= ask.Limit {
		note(page)
	}
	shape := filterShape(ask)
	for _, f := range sent {
		if f.Limit <= 0 || filterShape(f) != shape || !sharesAuthor(f.Authors, ask.Authors) {
			continue
		}
		var got []*nostr.Event
		for _, ev := range all {
			if f.Matches(ev) {
				got = append(got, ev)
			}
		}
		if pg := pageOf(got); pg.Count >= f.Limit {
			note(pg)
		}
	}
	if stop == nil {
		return page
	}
	// A full page whose oldest is the stop (already stepped back): nextCursor
	// moves until there.
	return cursorPage{Count: max(ask.Limit, page.Count, 1), Oldest: *stop}
}

// sharesAuthor: a and b name one author in common, or both name none.
func sharesAuthor(a, b []string) bool {
	if len(a) == 0 || len(b) == 0 {
		return len(a) == 0 && len(b) == 0
	}
	for _, x := range b {
		if slices.Contains(a, x) {
			return true
		}
	}
	return false
}

// plannerFiltersPerReq: filters in one REQ. Many relays refuse a REQ with more (our own vault
// relays take 8: meshMaxFilters, vaultReadMaxFilters), so a window's merged
// filters for one relay past that go out as several REQs, side by side.
const plannerFiltersPerReq = 8

// execSplit runs filters on relay as one REQ, or as several side by side
// when there are more than the relay takes. Each REQ's answer is kept apart
// (howEnded).
func (p *relayPlanner) execSplit(ctx context.Context, relay string, filters nostr.Filters) []reqPart {
	per := plannerFiltersPerReq // NIP-11 max_filters isn't parsed by our go-nostr fork
	if len(filters) <= per {
		return []reqPart{{filters: filters, ans: p.exec(ctx, relay, filters)}}
	}
	var parts []reqPart
	for batch := range slices.Chunk(filters, per) {
		parts = append(parts, reqPart{filters: batch})
	}
	var wg sync.WaitGroup
	for i := range parts {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			parts[i].ans = p.exec(ctx, relay, parts[i].filters)
		}(i)
	}
	wg.Wait()
	return parts
}

var errNoPool = errors.New("relay pool not running")

// subscribeOnce sends one REQ to url through the engine pool and collects
// what comes back until EOSE, CLOSED or ctx ends. A rate-limit CLOSED holds
// the relay in the status book.
func subscribeOnce(ctx context.Context, url string, filters nostr.Filters) relayAnswer {
	p := pool
	if p == nil {
		return relayAnswer{Err: errNoPool}
	}
	r, err := p.EnsureRelay(url)
	if err != nil {
		return relayAnswer{Err: err}
	}
	sub, err := r.Subscribe(ctx, filters)
	if err != nil {
		return relayAnswer{Err: err}
	}
	defer sub.Unsub()
	// Quiet for plannerReqTimeout with no new note and no EOSE: the relay
	// isn't answering. Only a new id resets the wait, and once the filters'
	// limits are all sent the REQ is done, so a relay replaying one note
	// can't hold it (or grow it) for importPageMax (Tron, #3522 should-fix
	// 3; askRelayIdle's rule, PR 1654).
	idle := time.NewTimer(plannerReqTimeout)
	defer idle.Stop()
	// Each filter counts its own events (one event counts toward every
	// filter it matches); the REQ is complete early only when every filter
	// has its full limit. A summed limit let one filter a relay over-sent
	// fill the total while another was still short, and claimed EOSE for it
	// (Tron, #3522 recheck).
	counts := make([]int, len(filters))
	capped := len(filters) > 0
	for _, f := range filters {
		if f.Limit <= 0 {
			capped = false
		}
	}
	full := func() bool {
		if !capped {
			return false
		}
		for i, f := range filters {
			if counts[i] < f.Limit {
				return false
			}
		}
		return true
	}
	got := map[string]bool{}
	room := newFilterRoom(filters)
	var ans relayAnswer
	add := func(ev *nostr.Event) bool {
		if ev == nil || got[ev.ID] {
			return false
		}
		var matches []int
		for i, f := range filters {
			if f.Matches(ev) {
				matches = append(matches, i)
			}
		}
		if !room.take(matches) {
			return false // matches nothing asked for, or more than the limits allow
		}
		for _, i := range matches {
			counts[i]++
		}
		got[ev.ID] = true
		ans.Events = append(ans.Events, ev)
		return true
	}
	for {
		select {
		case <-idle.C:
			ans.Err = context.DeadlineExceeded
			return ans
		case ev, ok := <-sub.Events:
			if !ok {
				return ans
			}
			if !add(ev) {
				continue
			}
			if full() {
				ans.EOSE = true // every filter's page is in
				return ans
			}
			if !idle.Stop() {
				select {
				case <-idle.C:
				default:
				}
			}
			idle.Reset(plannerReqTimeout)
		case <-sub.EndOfStoredEvents:
			ans.EOSE = true
			// Events already handed over before the EOSE.
			for {
				select {
				case ev, ok := <-sub.Events:
					if ok {
						add(ev)
						continue
					}
				default:
				}
				return ans
			}
		case reason := <-sub.ClosedReason:
			ans.Closed = reason
			relayStatuses.noteClosed(url, reason)
			return ans
		case <-ctx.Done():
			ans.Err = ctx.Err()
			return ans
		}
	}
}

// filterRoom holds a REQ to its filters' limits, each on its own: the events
// kept are never more than the relay could send keeping to every limit. An
// event is charged to one filter it matches; when those are full, one they
// hold moves to another filter it matches, so an event two filters share
// never costs the room of an event only one of them asked for.
type filterRoom struct {
	filters nostr.Filters
	held    [][][]int // per filter: the matches of each event charged to it
}

func newFilterRoom(filters nostr.Filters) *filterRoom {
	return &filterRoom{filters: filters, held: make([][][]int, len(filters))}
}

// take charges an event matching the filters at matches; false when there is
// no room for it. A filter without a limit always has room.
func (r *filterRoom) take(matches []int) bool {
	return r.charge(matches, make([]bool, len(r.filters)))
}

func (r *filterRoom) charge(matches []int, tried []bool) bool {
	for _, i := range matches {
		if tried[i] {
			continue
		}
		tried[i] = true
		limit := r.filters[i].Limit
		if limit <= 0 {
			return true
		}
		if len(r.held[i]) < limit {
			r.held[i] = append(r.held[i], matches)
			return true
		}
		for k, other := range r.held[i] {
			if r.charge(other, tried) {
				r.held[i][k] = matches
				return true
			}
		}
	}
	return false
}

// relaysFetch is one filter asked of several relays at once.
type relaysFetch struct {
	Events []*nostr.Event // deduped by id
	// Answered: at least one relay sent EOSE. Complete: every relay asked
	// sent EOSE without reaching its own cap, so what none of them sent they
	// don't have (Tron, #3516 should-fix 4: one short answer while another
	// relay is down or capped proves nothing about the rest).
	Answered bool
	Complete bool
}

// relayDefaultCap is the cap assumed for a relay whose NIP-11 doesn't say.
const relayDefaultCap = 500

// fetchFromRelays asks f of every relay, side by side, through the pool
// (importPage: one REQ, until EOSE, CLOSED, a full page or idle).
func fetchFromRelays(ctx context.Context, relays []string, f nostr.Filter) relaysFetch {
	var (
		mu  sync.Mutex
		out = relaysFetch{Complete: len(relays) > 0}
		wg  sync.WaitGroup
	)
	seen := map[string]bool{}
	for _, url := range relays {
		warmRelayInfo(url)
		wg.Add(1)
		go func(url string) {
			defer wg.Done()
			evs, eose := importPage(ctx, url, f) // EOSE-aware, idle-bounded, notes CLOSED
			mu.Lock()
			defer mu.Unlock()
			for _, ev := range evs {
				if !seen[ev.ID] {
					seen[ev.ID] = true
					out.Events = append(out.Events, ev)
				}
			}
			if eose {
				out.Answered = true
			}
			if !eose || len(evs) >= relayCapFor(url, f.Limit) {
				out.Complete = false
			}
		}(url)
	}
	wg.Wait()
	return out
}

// warmRelayInfo starts url's NIP-11 fetch when the cache has none, without
// waiting for it, so relayCapFor knows the relay's own cap next time (Tron,
// #3516 should-fix 5). The cache shares fetches and skips held relays.
var warmRelayInfo = func(url string) {
	if _, ok := relayInfos.peek(url); ok {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel() // get starts the shared fetch and returns at once
	relayInfos.get(ctx, url)
}

// relayCapFor: the most events url sends for one filter asking limit: its
// NIP-11 max_limit when known, else relayDefaultCap.
func relayCapFor(url string, limit int) int {
	c := relayDefaultCap
	if info, ok := relayInfos.peek(url); ok && info.Limitation != nil && info.Limitation.MaxLimit > 0 {
		c = info.Limitation.MaxLimit
	}
	if limit > 0 && limit < c {
		c = limit
	}
	return c
}
