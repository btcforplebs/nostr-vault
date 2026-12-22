package nip46

import (
	"context"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// replySubs holds at most one open reply subscription per relay, shared by
// every RPC in flight. A burst of bunker calls (DM decrypts) used to open one
// REQ each; a relay that refuses the extra ones with a NOTICE instead of a
// CLOSED left each of those requests waiting the full replySubWait.
type replySubs struct {
	mu    sync.Mutex
	byURL map[string]*replySub
	// waiting counts the requests on each relay that have joined and not left,
	// whichever subscription they joined. It decides when the open one closes.
	waiting map[string]int
}

type replySub struct {
	ctx    context.Context // ends when the sub is closed or its socket dies
	cancel context.CancelFunc
	ready  chan struct{} // closed after EOSE, CLOSED, socket end or replySubWait
	relay  *nostr.Relay  // the relay to publish on; set before ready closes
}

// joinReplySub makes sure a kind-24133 subscription for answers to us is open
// on url, opening it if none is alive, and returns once it is ready. It returns
// the relay to publish on (a fresh one if the socket turned out to be dead) and
// a release func the caller runs when its RPC is over.
func (bunker *BunkerClient) joinReplySub(url string, relay *nostr.Relay) (*nostr.Relay, func()) {
	rs, opener := bunker.replySubs.join(bunker.baseCtx(), url)
	if opener {
		rs.relay = bunker.openReplySub(rs, url, relay)
		close(rs.ready)
	} else {
		<-rs.ready
	}
	release := func() { bunker.replySubs.leave(url) }
	if rs.relay == nil || !rs.relay.IsConnected() {
		return relay, release
	}
	return rs.relay, release
}

func (bunker *BunkerClient) baseCtx() context.Context {
	if bunker.ctx != nil {
		return bunker.ctx
	}
	return context.Background()
}

// join returns the live sub for url with one more reference, or a new one the
// caller must open (opener = true).
func (r *replySubs) join(base context.Context, url string) (*replySub, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.byURL == nil {
		r.byURL = map[string]*replySub{}
		r.waiting = map[string]int{}
	}
	r.waiting[url]++
	if rs := r.byURL[url]; rs != nil && rs.ctx.Err() == nil {
		return rs, false
	}
	ctx, cancel := context.WithCancel(base)
	rs := &replySub{ctx: ctx, cancel: cancel, ready: make(chan struct{})}
	r.byURL[url] = rs
	return rs, true
}

// leave ends one request's wait. The subscription closes with the last request
// waiting on url, not with the last one that joined it: after a socket drop
// the open one may have been opened by another request, and an answer to a
// request that joined the old one can come on it just as that other request
// ends. The relay counts the answer as delivered and won't send it again.
func (r *replySubs) leave(url string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.waiting[url]--
	if r.waiting[url] > 0 {
		return
	}
	delete(r.waiting, url)
	if rs := r.byURL[url]; rs != nil {
		rs.cancel()
		delete(r.byURL, url)
	}
}

// open counts the reply subs alive now (for tests).
func (r *replySubs) open() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	n := 0
	for _, rs := range r.byURL {
		if rs.ctx.Err() == nil {
			n++
		}
	}
	return n
}

// openReplySub subscribes on relay under rs.ctx, routes what it gets to
// handleReply, and returns once the relay sent EOSE (or CLOSED, or the socket
// ended, or replySubWait passed). If the socket turned out to be dead it dials
// once more. It returns the relay the sub is on, or nil if it couldn't open one
// (the long listener is still there; rs is then marked dead).
func (bunker *BunkerClient) openReplySub(rs *replySub, url string, relay *nostr.Relay) *nostr.Relay {
	since := nostr.Now() - 10
	filters := nostr.Filters{{
		Tags:  nostr.TagMap{"p": []string{bunker.clientPublicKey}},
		Kinds: []int{nostr.KindNostrConnect},
		Since: &since,
	}}

	sub, err := relay.Subscribe(rs.ctx, filters, nostr.WithLabel("bunker46reply"))
	if err != nil {
		// a socket that died but wasn't noticed yet: drop it and dial again
		relay.Close()
		if fresh, err2 := bunker.pool.EnsureRelay(url); err2 == nil {
			relay = fresh
			sub, err = relay.Subscribe(rs.ctx, filters, nostr.WithLabel("bunker46reply"))
		}
		if err != nil {
			rs.cancel()
			return nil
		}
	}

	go func() {
		// a sub whose socket died must not be joined again
		defer rs.cancel()
		for {
			select {
			case <-sub.Context.Done():
				return
			case ie, ok := <-sub.Events:
				if !ok {
					return
				}
				bunker.handleReply(ie, bunker.sharedSecret, bunker.conversationKey)
			}
		}
	}()

	timer := time.NewTimer(replySubWait)
	defer timer.Stop()
	select {
	case <-sub.EndOfStoredEvents:
	case <-sub.ClosedReason:
	case <-sub.Context.Done():
	case <-timer.C:
	}
	return relay
}

// ListenUntil keeps the reply subscription on url open until ctx ends, so an
// answer that comes after the RPC that opened it still reaches the request
// waiting for it. relay is the open socket to url.
func (bunker *BunkerClient) ListenUntil(ctx context.Context, url string, relay *nostr.Relay) {
	_, release := bunker.joinReplySub(url, relay)
	defer release()
	<-ctx.Done()
}
