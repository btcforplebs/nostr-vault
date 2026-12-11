package main

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"sync"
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
	plannerReqTimeout       = 10 * time.Second
)

// relayAnswer is how one REQ to one relay ended.
type relayAnswer struct {
	Events []*nostr.Event
	EOSE   bool   // the relay said it sent everything it has
	Closed string // CLOSED reason, if it closed the REQ
	Err    error  // could not dial or subscribe
}

// failed: the relay did not answer this REQ (no EOSE).
func (a relayAnswer) failed() bool { return !a.EOSE }

// planAsk is one caller's ask before merging.
type planAsk struct {
	Relay  string
	Filter nostr.Filter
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
	pa := &pendingAsk{ask: planAsk{Relay: relay, Filter: f}, done: make(chan relayAnswer, 1)}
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
		chans[i] = p.Ask(a.Relay, a.Filter)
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

// flush closes the window and sends its REQs.
func (p *relayPlanner) flush() {
	p.mu.Lock()
	window := p.open
	p.open = nil
	p.mu.Unlock()
	if len(window) == 0 {
		return
	}
	asks := make([]planAsk, len(window))
	for i, pa := range window {
		asks[i] = pa.ask
	}
	for _, req := range mergeAsks(asks) {
		var mine []*pendingAsk
		for _, pa := range window {
			if pa.ask.Relay == req.Relay {
				mine = append(mine, pa)
			}
		}
		p.spawn(func() { p.send(req, mine) })
	}
}

// send runs one REQ and hands each ask its share.
func (p *relayPlanner) send(req planReq, mine []*pendingAsk) {
	{
		ctx, cancel := context.WithTimeout(context.Background(), plannerReqTimeout)
		defer cancel()
		ans := p.exec(ctx, req.Relay, req.Filters)
		for _, pa := range mine {
			one := relayAnswer{EOSE: ans.EOSE, Closed: ans.Closed, Err: ans.Err}
			for _, ev := range ans.Events {
				if pa.ask.Filter.Matches(ev) {
					one.Events = append(one.Events, ev)
				}
			}
			pa.done <- one
		}
	}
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
	var ans relayAnswer
	for {
		select {
		case ev, ok := <-sub.Events:
			if !ok {
				return ans
			}
			if ev != nil {
				ans.Events = append(ans.Events, ev)
			}
		case <-sub.EndOfStoredEvents:
			ans.EOSE = true
			// Events already handed over before the EOSE.
			for {
				select {
				case ev, ok := <-sub.Events:
					if ok && ev != nil {
						ans.Events = append(ans.Events, ev)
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

// relaysFetch is one filter asked of several relays at once.
type relaysFetch struct {
	Events []*nostr.Event // deduped by id
	// Answered: at least one relay sent EOSE. Complete: one did without
	// reaching its own cap, so what it didn't send it doesn't have.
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
		out relaysFetch
		wg  sync.WaitGroup
	)
	seen := map[string]bool{}
	for _, url := range relays {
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
				if len(evs) < relayCapFor(url, f.Limit) {
					out.Complete = true
				}
			}
		}(url)
	}
	wg.Wait()
	return out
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
