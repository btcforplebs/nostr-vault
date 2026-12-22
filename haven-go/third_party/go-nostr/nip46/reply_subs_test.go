package nip46

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/nbd-wtf/go-nostr"
)

type replyTarget struct {
	conn *websocket.Conn
	id   string
}

// replyTargets lists the open per-request reply subscriptions, without the
// long listener.
func (r *cutRelay) replyTargets() []replyTarget {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []replyTarget
	for c, subs := range r.conns {
		for id := range subs {
			if strings.Contains(id, "bunker46reply") {
				out = append(out, replyTarget{c, id})
			}
		}
	}
	return out
}

func waitUntil(t *testing.T, what string, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for: %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func (r *replySubs) waitingOn(url string) int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.waiting[url]
}

type rpcResult struct {
	res string
	err error
}

// slowSigner is a relay whose signer keeps back its answers to "slow".
func slowSigner(t *testing.T) (*cutRelay, *BunkerClient, chan nostr.Event) {
	relay := newCutRelay(t)
	held := make(chan nostr.Event, 8)
	relay.hold = func(req Request, reply nostr.Event) bool {
		if req.Method != "slow" {
			return false
		}
		held <- reply
		return true
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	bunker := NewBunker(ctx, nostr.GeneratePrivateKey(), relay.signerPK, []string{relay.url()}, nostr.NewSimplePool(ctx), func(string) {})
	waitUntil(t, "the long listener", func() bool {
		relay.mu.Lock()
		defer relay.mu.Unlock()
		return relay.openSubsLocked() == 1
	})
	return relay, bunker, held
}

func startSlow(ctx context.Context, bunker *BunkerClient) chan rpcResult {
	done := make(chan rpcResult, 1)
	go func() {
		res, err := bunker.RPC(ctx, "slow", nil)
		done <- rpcResult{res, err}
	}()
	return done
}

func ping(t *testing.T, bunker *BunkerClient) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if res, err := bunker.RPC(ctx, "ping", nil); err != nil || res != "pong" {
		t.Fatalf("ping: got %q, %v", res, err)
	}
}

// cutWhileWaiting drops the socket under a waiting request and returns once the
// client has noticed.
func cutWhileWaiting(t *testing.T, relay *cutRelay, bunker *BunkerClient) {
	t.Helper()
	relay.cut()
	waitUntil(t, "the client to notice the dead socket", func() bool { return bunker.replySubs.open() == 0 })
}

// A sign waits for its tap when the socket drops. Another request opens the
// next socket and its reply subscription, and the signer sends the sign's
// answer there just as that other request ends. The signer counts it as
// delivered and won't send it again, so the subscription must still be open.
func TestAnswerOnAnotherRequestsReplySubReachesWaitingRequest(t *testing.T) {
	relay, bunker, held := slowSigner(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	slow := startSlow(ctx, bunker)
	answer := <-held

	cutWhileWaiting(t, relay, bunker)

	// what the signer sees open while it answers the other request
	seen := make(chan []replyTarget, 1)
	relay.beforeReply = func(nostr.Event) { seen <- relay.replyTargets() }
	ping(t, bunker)
	to := <-seen
	if len(to) != 1 {
		t.Fatalf("the other request had %d reply subs open, want 1", len(to))
	}

	// give a CLOSE time to take effect in the client, then answer on that
	// subscription anyway: the answer and the CLOSE crossed on the way
	time.Sleep(50 * time.Millisecond)
	relay.write(to[0].conn, []any{"EVENT", to[0].id, answer})

	select {
	case got := <-slow:
		if got.err != nil || got.res != "pong" {
			t.Fatalf("waiting request: got %q, %v", got.res, got.err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("the answer came on the other request's reply sub and was lost")
	}
}

// Keeping the subscription for every waiting request must not leave it open
// when none is left, however the last one ended.
func TestReplySubClosesWhenNoRequestWaits(t *testing.T) {
	allClosed := func(t *testing.T, relay *cutRelay, bunker *BunkerClient) {
		t.Helper()
		waitUntil(t, "every request to leave and the reply sub to close", func() bool {
			bunker.replySubs.mu.Lock()
			defer bunker.replySubs.mu.Unlock()
			return len(bunker.replySubs.waiting) == 0 && len(bunker.replySubs.byURL) == 0
		})
		waitUntil(t, "the relay to see it closed", func() bool { return len(relay.replyTargets()) == 0 })
	}

	t.Run("answered", func(t *testing.T) {
		relay, bunker, _ := slowSigner(t)
		ping(t, bunker)
		allClosed(t, relay, bunker)
	})

	t.Run("timeout", func(t *testing.T) {
		relay, bunker, _ := slowSigner(t)
		ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
		defer cancel()
		if got := <-startSlow(ctx, bunker); got.err == nil {
			t.Fatal("want a timeout")
		}
		allClosed(t, relay, bunker)
	})

	t.Run("cancel", func(t *testing.T) {
		relay, bunker, held := slowSigner(t)
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		slow := startSlow(ctx, bunker)
		<-held
		cancel()
		<-slow
		allClosed(t, relay, bunker)
	})

	t.Run("dead socket, nothing opened after it", func(t *testing.T) {
		relay, bunker, held := slowSigner(t)
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		slow := startSlow(ctx, bunker)
		<-held
		cutWhileWaiting(t, relay, bunker)
		cancel()
		<-slow
		allClosed(t, relay, bunker)
	})

	t.Run("dead socket, another request opened the next one", func(t *testing.T) {
		relay, bunker, held := slowSigner(t)
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		slow := startSlow(ctx, bunker)
		<-held
		cutWhileWaiting(t, relay, bunker)
		ping(t, bunker)
		waitUntil(t, "the other request to leave", func() bool { return bunker.replySubs.waitingOn(relay.url()) == 1 })
		if n := bunker.replySubs.open(); n != 1 {
			t.Fatalf("%d reply subs open while a request waits, want 1", n)
		}
		cancel()
		<-slow
		allClosed(t, relay, bunker)
	})

	t.Run("failed dial", func(t *testing.T) {
		relay, bunker, _ := slowSigner(t)
		conn, err := bunker.pool.EnsureRelay(relay.url())
		if err != nil {
			t.Fatal(err)
		}
		conn.Close()
		relay.srv.Listener.Close()
		_, release := bunker.joinReplySub(relay.url(), conn)
		if n := bunker.replySubs.open(); n != 0 {
			t.Fatalf("%d reply subs open without a socket, want 0", n)
		}
		release()
		allClosed(t, relay, bunker)
	})
}
