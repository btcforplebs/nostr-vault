package main

import (
	"context"
	"time"

	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/pkg/runsafe"
)

// The lookup the sign-ins wait for. It has connections of its own that never
// sign in: through the pool, a seed relay that wants a sign-in would wait for
// the very lookup it is asked in. The apps make every Write relay a seed.

const (
	// Together under the 5 s a post waits for one relay.
	neverConnectLookUp = 4 * time.Second
	// neverConnectGrace is what the others get once one has answered.
	neverConnectGrace    = 1500 * time.Millisecond
	neverConnectAskAgain = time.Minute // after a lookup nobody answered, doubling
	neverConnectDoubles  = 4
)

// signIn: nil when raw may get a sign-in. An unknown list is looked up first,
// and the sign-in waits for that.
func (n *neverConnectLists) signIn(ctx context.Context, raw string) error {
	_, known := n.read()
	if !known && !n.blocks(raw) {
		select {
		case <-n.startLookUp():
		case <-ctx.Done():
		}
		_, known = n.read()
	}
	switch {
	case n.blocks(raw):
		return errSignInNeverConnect
	case !known:
		n.mu.Lock()
		n.refused = true
		n.mu.Unlock()
		return errSignInNeverConnectUnknown
	}
	return nil
}

// isKnown: whether a relay gets its sign-in does not wait for a lookup.
func (n *neverConnectLists) isKnown() bool {
	_, known := n.read()
	return known
}

// start looks the lists up before anything needs them, when there is a key to
// sign in with and an account whose list isn't known.
func (n *neverConnectLists) start() {
	if relaySignInKey.Load() != nil && !n.isKnown() {
		n.startLookUp()
	}
}

// answeredLate is closed by the next lookup that succeeds after a sign-in was
// refused for want of one.
func (n *neverConnectLists) answeredLate() <-chan struct{} {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.late
}

// startLookUp runs one lookup at a time, and none for a while after a failed
// one. done closes when it has ended either way.
func (n *neverConnectLists) startLookUp() (done <-chan struct{}) {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.looking != nil {
		return n.looking
	}
	ch := make(chan struct{})
	if time.Now().Before(n.askAfter) {
		close(ch)
		return ch
	}
	n.looking = ch
	n.running.Add(1)
	ctx := n.ctx
	runsafe.Go("neverConnect.lookUp", func() {
		defer n.running.Done()
		ok := false
		defer func() { n.lookedUp(ctx, ch, ok) }()
		first := n.first
		if first == nil {
			first = n.askUnsigned
		}
		_, ok = n.lookUpWith(ctx, neverConnectAccounts(), first)
	})
	return ch
}

func (n *neverConnectLists) lookedUp(ctx context.Context, ch chan struct{}, ok bool) {
	n.mu.Lock()
	n.looking = nil
	late := ok && n.refused
	switch {
	case ok:
		n.failed, n.refused = 0, false
	case ctx.Err() == nil:
		wait := neverConnectAskAgain << min(n.failed, neverConnectDoubles)
		n.failed++
		n.askAfter = time.Now().Add(wait)
		time.AfterFunc(wait, func() { n.again(ctx) })
	}
	if late {
		close(n.late) // the live subscriptions open again (watchInboxRelays)
		n.late = make(chan struct{})
	}
	n.mu.Unlock()
	if late {
		nostr.RetryAutoAuthFailures()
	}
	close(ch)
	if ok && ctx.Err() == nil {
		// A relay that wanted a sign-in may have the list, or the last word
		// that there is none: it gets one now.
		_, _ = n.lookUp(ctx, neverConnectAccounts())
	}
}

// again tries once more while a sign-in is still owed.
func (n *neverConnectLists) again(ctx context.Context) {
	n.mu.Lock()
	owed := n.refused && n.ctx == ctx && ctx.Err() == nil
	if owed {
		n.askAfter = time.Time{}
	}
	n.mu.Unlock()
	if owed {
		n.startLookUp()
	}
}

// askUnsigned asks the seed relays without ever signing in. One that only
// answers after a sign-in can't say: it counts as heard from, or an owner whose
// relays all want one would never be signed in, but not towards all.
func (n *neverConnectLists) askUnsigned(ctx context.Context, f nostr.Filter) (found []*nostr.Event, answered, all bool) {
	ctx, cancel := context.WithTimeout(ctx, neverConnectLookUp)
	defer cancel()
	type answer struct {
		found         []*nostr.Event
		ended, signIn bool
	}
	seeds := n.without(n.seeds())
	answers := make(chan answer, len(seeds))
	for _, seed := range seeds {
		runsafe.Go("neverConnect.ask", func() {
			var a answer
			defer func() { answers <- a }()
			a.found, a.ended, a.signIn = askOneUnsigned(ctx, seed, f)
		})
	}
	ended := 0
	for range seeds {
		a := <-answers
		found = append(found, a.found...)
		answered = answered || a.ended || a.signIn
		if a.ended {
			if ended++; ended == 1 {
				defer time.AfterFunc(neverConnectGrace, cancel).Stop()
			}
		}
	}
	return found, answered, ended == len(seeds)
}

func askOneUnsigned(ctx context.Context, url string, f nostr.Filter) (found []*nostr.Event, ended, signIn bool) {
	if relayStatuses.blocked(url) != nil {
		return nil, false, false
	}
	relay := nostr.NewRelay(ctx, url, nostr.WithRequestHeader{"User-Agent": []string{config.UserAgent}},
		nostr.WithNoticeHandler(func(string) {}))
	if relay.Connect(ctx) != nil {
		return nil, false, false
	}
	defer relay.Close()
	sub, err := relay.Subscribe(ctx, nostr.Filters{f})
	if err != nil {
		return nil, false, false
	}
	defer sub.Unsub()
	for {
		select {
		case ev, ok := <-sub.Events:
			if !ok {
				return found, false, false
			}
			found = append(found, ev)
		case <-sub.EndOfStoredEvents:
			return found, sub.Context.Err() == nil, false
		case reason := <-sub.ClosedReason:
			return found, false, extraWantsSignIn(reason)
		case <-ctx.Done():
			return found, false, false
		}
	}
}
