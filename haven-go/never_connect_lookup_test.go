package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/nbd-wtf/go-nostr"
)

// openRelay takes every post and answers every REQ with EOSE, or never when
// silent.
func openRelay(t *testing.T, silent bool) (url string, posts *atomic.Int32) {
	t.Helper()
	posts = &atomic.Int32{}
	up := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer c.Close()
		for {
			_, msg, err := c.ReadMessage()
			var frame []json.RawMessage
			if err != nil || json.Unmarshal(msg, &frame) != nil || len(frame) < 2 {
				return
			}
			switch string(frame[0]) {
			case `"REQ"`:
				if !silent {
					c.WriteMessage(websocket.TextMessage, []byte(`["EOSE",`+string(frame[1])+`]`))
				}
			case `"EVENT"`:
				var ev nostr.Event
				json.Unmarshal(frame[1], &ev)
				posts.Add(1)
				c.WriteMessage(websocket.TextMessage, []byte(`["OK","`+ev.ID+`",true,""]`))
			}
		}
	}))
	t.Cleanup(srv.Close)
	return nostr.NormalizeURL("ws" + strings.TrimPrefix(srv.URL, "http")), posts
}

// firstStart is an owner with nothing stored, and the real lookups on seeds.
func firstStart(t *testing.T, write, seeds []string) (sk string, q *blastQueue) {
	t.Helper()
	sk = signInSetup(t, write...)
	if err := setRelaySignInKey(sk); err != nil {
		t.Fatal(err)
	}
	neverConnect.ask, neverConnect.first = nil, nil
	neverConnect.seeds = func() []string { return seeds }
	return sk, openBlastQueue(t.TempDir() + "/q.json")
}

// The first post of a first start reaches a paid relay, whatever the seeds are.
func TestFirstPostReachesAPaidRelay(t *testing.T) {
	for name, pick := range map[string][]int{
		"a paid and an open one": {0, 1}, "an open and a silent one": {1, 2}, "a paid and a silent one": {0, 2}, "a paid and a dead one": {0, 3}, "only a paid one": {0},
	} {
		t.Run(name, func(t *testing.T) {
			paid := newAuthRelay(t)
			open, got := openRelay(t, false)
			silent, _ := openRelay(t, true)
			var seeds []string
			for _, i := range pick {
				seeds = append(seeds, []string{paid.url, open, silent, "ws://127.0.0.1:1"}[i])
			}
			sk, q := firstStart(t, []string{paid.url, open}, seeds)
			started := time.Now()
			blastOrKeep(context.Background(), q, signInNote(t, sk))
			if took := time.Since(started); !slices.Contains(pick, 2) && took > 2*time.Second {
				t.Errorf("every seed relay had answered or was gone, and the post took %v", took)
			}
			if paid.auths.Load() != 1 || paid.events.Load() != 2 || got.Load() != 1 || len(q.snapshot()) != 0 {
				t.Errorf("paid relay: %d sign-ins, %d sends, the open one has %d, %d kept; want 1, 2, 1, 0", paid.auths.Load(), paid.events.Load(), got.Load(), len(q.snapshot()))
			}
		})
	}
}

// The live message subscription's own call stays open on a paid relay.
func TestLiveMessagesOnAPaidRelayAtAFirstStart(t *testing.T) {
	paid := newAuthRelay(t)
	open, _ := openRelay(t, false)
	for _, seeds := range [][]string{{paid.url, open}, {paid.url}} {
		firstStart(t, []string{paid.url, open}, seeds)
		ctx, cancel := context.WithCancel(context.Background())
		eose := make(chan struct{})
		before := paid.auths.Load()
		pool.SubManyNotifyEOSE(ctx, []string{paid.url, open}, liveDMFilters([]string{config.OwnerPubKey}, 0), eose, nostr.WithResumeWindow(liveDMWindow))
		select {
		case <-eose:
		case <-time.After(8 * time.Second):
			t.Fatal("not every relay answered")
		}
		neverConnect.running.Wait()
		r, _ := pool.Relays.Load(paid.url)
		if r.Subscriptions.Size() != 1 || paid.auths.Load()-before != 1 {
			t.Errorf("%d live subscriptions and %d sign-ins on the paid relay, want 1 and 1", r.Subscriptions.Size(), paid.auths.Load()-before)
		}
		cancel()
		pool.Close("done")
	}
}

// No seed relay answers at first. What was refused is made up for later.
func TestALateLookUpMakesUpForWhatWasRefused(t *testing.T) {
	paid := newAuthRelay(t)
	open, got := openRelay(t, false)
	sk, q := firstStart(t, []string{paid.url, open}, nil)
	neverConnect.answer(nil, false, false)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	inbox := watchInboxRelays(ctx, make(chan struct{}), []string{paid.url, open})
	_, sub, end := inbox.session(ctx)

	blastOrKeep(ctx, q, signInNote(t, sk))
	if paid.auths.Load() != 0 || got.Load() != 1 || len(q.snapshot()) != 1 {
		t.Fatalf("%d sign-ins, the open relay has %d, %d kept; want 0, 1, 1", paid.auths.Load(), got.Load(), len(q.snapshot()))
	}
	neverConnect.running.Wait()
	neverConnect.answer(nil, true, true)
	neverConnect.again(neverConnect.ctx) // its timer
	select {
	case <-sub.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("the live session was not opened again")
	}
	if !end() {
		t.Error("it would back off before opening again")
	}
	saved := blastClock
	defer func() { blastClock = saved }()
	blastClock = func() time.Time { return saved().Add(2 * time.Minute) }
	q.local = outboxDB
	retryPendingOnce(ctx, q)
	if paid.auths.Load() != 1 || paid.events.Load() != 3 || len(q.snapshot()) != 0 {
		t.Errorf("then %d sign-ins, %d sends to the paid relay, %d kept; want 1, 3, 0", paid.auths.Load(), paid.events.Load(), len(q.snapshot()))
	}
}

// A paid relay can't say before the sign-in; it is asked again after it.
func TestTheListOnAPaidRelayCountsOnceItIsSignedInTo(t *testing.T) {
	paid := newAuthRelay(t)
	sk, _ := firstStart(t, []string{paid.url}, []string{paid.url})
	list := relayListOf(t, sk, nostr.KindBlockedRelayList, nostr.Tag{"relay", "wss://bad.example"})
	neverConnect.ask = func(ctx context.Context, f nostr.Filter) ([]*nostr.Event, bool, bool) {
		found, answered, all := neverConnect.askSeeds(ctx, f)
		if answered {
			found = append(found, list)
		}
		return found, answered, all
	}
	if got := fetchAll(t, paid.url, 1); got != 1 {
		t.Fatal("the paid relay did not serve")
	}
	neverConnect.running.Wait()
	if !neverConnect.blocks("wss://bad.example") {
		t.Error("its list was not read")
	}
}

func TestBlockingARelayCountsAtOnce(t *testing.T) {
	r := newAuthRelay(t)
	sk := signInSetup(t, r.url)
	setRelaySignInKey(sk)
	neverConnect.noList[config.OwnerPubKey] = time.Now().Unix()
	if err := signFor(r.url); err != nil {
		t.Fatal(err)
	}
	list := relayListOf(t, sk, nostr.KindBlockedRelayList, nostr.Tag{"relay", r.url})
	if err := outboxDB.ReplaceEvent(context.Background(), list); err != nil {
		t.Fatal(err)
	}
	neverConnect.noteSaved(context.Background(), list)
	if err := signFor(r.url); err != errSignInNeverConnect {
		t.Errorf("signed after it was blocked: %v", err)
	}
}

// The one with the list takes its time.
func TestASlowSeedRelayStillKeepsABlockedOneFromASignIn(t *testing.T) {
	blocked := newAuthRelay(t)
	open, _ := openRelay(t, false)
	slow := newExtraFake(t, 10)
	slow.page = func(int) string { time.Sleep(2 * time.Second); return "" }
	sk, q := firstStart(t, []string{blocked.url, open}, []string{open, slow.url})
	slow.add(relayListOf(t, sk, nostr.KindBlockedRelayList, nostr.Tag{"relay", blocked.url}))
	blastOrKeep(context.Background(), q, signInNote(t, sk))
	neverConnect.running.Wait()
	if n := blocked.auths.Load(); n != 0 || !neverConnect.blocks(blocked.url) {
		t.Errorf("signed in %d times, blocked now: %v", n, neverConnect.blocks(blocked.url))
	}
}
