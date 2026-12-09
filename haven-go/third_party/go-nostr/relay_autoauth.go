package nostr

import (
	"context"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// HAVEN PATCH: answer a relay's NIP-42 AUTH once per connection.
//
// With WithAutoAuth set, a REQ the relay CLOSES with "auth-required:" and an
// EVENT it refuses with OK false "auth-required:" make this connection sign
// in (one AUTH, shared by every REQ and EVENT on it, whatever the
// challenge), and after the relay's OK the refused REQ or EVENT is sent once
// more. Never twice: a relay that refuses again, or refuses the AUTH, gets
// its answer passed through to the caller. A new connection (the pool's next
// dial) starts fresh. Sign decides whether to sign at all (whose relay, which
// key); when it declines, nothing is sent and the caller gets the relay's
// own refusal.

// WithAutoAuth is a RelayOption; Sign is required.
type WithAutoAuth struct {
	// Sign signs the kind 22242 for url, or returns why it won't.
	Sign func(ctx context.Context, url string, ev *Event) error
	// Done, if set, hears how this connection's one sign-in ended: nil is
	// the relay's OK. A Sign error comes wrapped ("error signing auth event").
	Done func(url string, err error)
}

func (o WithAutoAuth) ApplyRelayOption(r *Relay) {
	if o.Sign != nil {
		a := o
		r.autoAuth = &a
	}
}

// autoAuthTimeout bounds the one AUTH: sign plus the relay's OK.
var autoAuthTimeout = 10 * time.Second

type autoAuthState struct {
	mu  sync.Mutex
	cur *autoAuthRound // the latest sign-in, nil before the first
}

// autoAuthRound is one sign-in. Its err belongs to it alone, so a caller
// waiting on an old round still gets that round's result after a key change
// has started a new one.
type autoAuthRound struct {
	done  chan struct{}
	err   error  // written before done closes
	epoch uint64 // autoAuthEpoch when this sign-in started
}

// autoAuthEpoch moves on with RetryAutoAuthFailures. A connection's failed
// sign-in from an earlier epoch is tried once more; a successful one stays.
var autoAuthEpoch atomic.Uint64

// RetryAutoAuthFailures lets every open connection whose one sign-in failed
// (no key yet, a key the relay refused) sign in again on its next refused
// REQ or EVENT: call it when the signing key changes, so a key handed over
// mid-run reaches sockets that are already open.
func RetryAutoAuthFailures() { autoAuthEpoch.Add(1) }

func isAuthRequired(reason string) bool { return strings.HasPrefix(reason, "auth-required:") }

// signInOnce runs this connection's one AUTH, or waits for the one already
// running and returns its result. The AUTH runs on the connection's own
// context, so a caller giving up doesn't spoil it for the others.
func (r *Relay) signInOnce(ctx context.Context) error {
	st := &r.autoAuthState
	epoch := autoAuthEpoch.Load()
	st.mu.Lock()
	if rd := st.cur; rd != nil && !rd.staleFailure(epoch) {
		st.mu.Unlock()
		select {
		case <-rd.done:
			return rd.err // written before done closed
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	rd := &autoAuthRound{done: make(chan struct{}), epoch: epoch}
	st.cur = rd
	st.mu.Unlock()

	actx, cancel := context.WithTimeout(r.connectionContext, autoAuthTimeout)
	err := r.Auth(actx, func(ev *Event) error { return r.autoAuth.Sign(actx, r.URL, ev) })
	cancel()
	rd.err = err
	close(rd.done)
	if r.autoAuth.Done != nil {
		r.autoAuth.Done(r.URL, err)
	}
	return err
}

// staleFailure: the sign-in ended in failure before the signing key last
// changed.
func (rd *autoAuthRound) staleFailure(epoch uint64) bool {
	if rd.epoch == epoch {
		return false
	}
	select {
	case <-rd.done:
		return rd.err != nil
	default:
		return false // still running: wait for it
	}
}

// publishSigningIn is Publish for a relay with WithAutoAuth: an EVENT refused
// with auth-required is sent once more after this connection signs in.
func (r *Relay) publishSigningIn(ctx context.Context, event Event) error {
	err := r.publish(ctx, event.ID, &EventEnvelope{Event: event})
	if err == nil || !strings.HasPrefix(err.Error(), "msg: auth-required:") {
		return err
	}
	if r.signInOnce(ctx) != nil {
		return err // the relay's own words
	}
	return r.publish(ctx, event.ID, &EventEnvelope{Event: event})
}

// closedAuthRequired handles a CLOSED auth-required for sub: the first one
// signs in and sends the REQ again; a second (or a failed sign-in) closes
// the subscription with the relay's reason, as without WithAutoAuth.
func (r *Relay) closedAuthRequired(sub *Subscription, reason string) bool {
	if r.autoAuth == nil || !isAuthRequired(reason) || !sub.authResent.CompareAndSwap(false, true) {
		return false
	}
	go func() {
		if r.signInOnce(sub.Context) == nil && sub.Context.Err() == nil {
			_ = sub.Fire() // a failed write cancels sub itself
			return
		}
		sub.handleClosed(reason)
	}()
	return true
}
