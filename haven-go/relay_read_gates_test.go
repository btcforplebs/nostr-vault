package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore/slicestore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// gateRelay serves rl; when lan is set every connection arrives as a LAN
// peer (192.168.1.50), the way the Mac app's 0.0.0.0 listener sees one.
func gateRelay(t *testing.T, rl *khatru.Relay, lan bool) string {
	t.Helper()
	db := &slicestore.SliceStore{}
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	rl.StoreEvent = append(rl.StoreEvent, db.SaveEvent)
	rl.QueryEvents = append(rl.QueryEvents, db.QueryEvents)
	rl.CountEvents = append(rl.CountEvents, db.CountEvents)
	h := http.Handler(rl)
	if lan {
		h = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			r.RemoteAddr = "192.168.1.50:5555"
			rl.ServeHTTP(w, r)
		})
	}
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)
	url := nostr.NormalizeURL("ws" + strings.TrimPrefix(srv.URL, "http"))
	rl.ServiceURL = url
	return url
}

func withAccounts(t *testing.T, pks ...string) {
	t.Helper()
	oldWL, oldPR := config.WhitelistedPubKeys, config.PrivateReaderPubKeys
	t.Cleanup(func() { config.WhitelistedPubKeys, config.PrivateReaderPubKeys = oldWL, oldPR })
	wl := map[string]struct{}{}
	for _, pk := range pks {
		wl[pk] = struct{}{}
	}
	config.WhitelistedPubKeys, config.PrivateReaderPubKeys = wl, nil
}

// readResult runs one REQ and reports the events or the CLOSED reason.
func readResult(t *testing.T, url string, f nostr.Filter, signAs string) ([]*nostr.Event, string) {
	t.Helper()
	return readResultOpts(t, url, f, signAs, nil)
}

// readResultWithHeader reads without signing in, dialling with h (an Origin,
// say).
func readResultWithHeader(t *testing.T, url string, f nostr.Filter, h http.Header) ([]*nostr.Event, string) {
	t.Helper()
	return readResultOpts(t, url, f, "", h)
}

func readResultOpts(t *testing.T, url string, f nostr.Filter, signAs string, h http.Header) ([]*nostr.Event, string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var opts []nostr.RelayOption
	if h != nil {
		opts = append(opts, nostr.WithRequestHeader(h))
	}
	rl, err := nostr.RelayConnect(ctx, url, opts...)
	if err != nil {
		t.Fatal(err)
	}
	defer rl.Close()
	if signAs != "" {
		// Ask once to get the challenge, then sign in, then read.
		sub, _ := rl.Subscribe(ctx, nostr.Filters{f})
		select {
		case <-sub.ClosedReason:
		case <-sub.EndOfStoredEvents:
		case <-ctx.Done():
		}
		sub.Unsub()
		if err := rl.Auth(ctx, func(ae *nostr.Event) error { return ae.Sign(signAs) }); err != nil {
			t.Fatalf("auth: %v", err)
		}
	}
	sub, err := rl.Subscribe(ctx, nostr.Filters{f})
	if err != nil {
		t.Fatal(err)
	}
	var got []*nostr.Event
	for {
		select {
		case ev := <-sub.Events:
			got = append(got, ev)
		case <-sub.EndOfStoredEvents:
			return got, ""
		case reason := <-sub.ClosedReason:
			return got, reason
		case <-ctx.Done():
			t.Fatal("read timed out")
		}
	}
}

func gateSeed(t *testing.T, url string, ev nostr.Event) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	rl, err := nostr.RelayConnect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer rl.Close()
	if err := rl.Publish(ctx, ev); err != nil {
		t.Fatal(err)
	}
}

func gateEvent(sk string, kind int, tags nostr.Tags) nostr.Event {
	ev := nostr.Event{Kind: kind, CreatedAt: nostr.Now(), Tags: tags, Content: "hi"}
	_ = ev.Sign(sk)
	return ev
}

func TestFeedReadGatedForLANPeers(t *testing.T) {
	owner := nostr.GeneratePrivateKey()
	ownerPK, _ := nostr.GetPublicKey(owner)
	withAccounts(t, ownerPK)
	follow := nostr.GeneratePrivateKey()

	rl := khatru.NewRelay()
	wireFeedReadPolicy(rl)
	local := gateRelay(t, rl, false)
	gateSeed(t, local, gateEvent(follow, 1, nil))

	// This machine's app reads as before.
	if got, reason := readResult(t, local, nostr.Filter{Kinds: []int{1}}, ""); reason != "" || len(got) != 1 {
		t.Fatalf("loopback read: %d events, closed %q", len(got), reason)
	}

	rl2 := khatru.NewRelay()
	wireFeedReadPolicy(rl2)
	lan := gateRelay(t, rl2, true)
	gateSeed(t, lan, gateEvent(follow, 1, nil))
	got, reason := readResult(t, lan, nostr.Filter{Kinds: []int{1}}, "")
	if len(got) != 0 || !strings.HasPrefix(reason, "auth-required:") {
		t.Fatalf("LAN read without sign-in: %d events, closed %q; want refused", len(got), reason)
	}
	if got, reason := readResult(t, lan, nostr.Filter{Kinds: []int{1}}, nostr.GeneratePrivateKey()); len(got) != 0 || reason == "" {
		t.Fatalf("LAN read signed in as a stranger: %d events, closed %q; want refused", len(got), reason)
	}
	if got, reason := readResult(t, lan, nostr.Filter{Kinds: []int{1}}, owner); reason != "" || len(got) != 1 {
		t.Fatalf("LAN read signed in as the owner: %d events, closed %q", len(got), reason)
	}
}

func TestFeedCountObeysReadPolicy(t *testing.T) {
	old := feedReadPolicy
	t.Cleanup(func() { feedReadPolicy = old })
	feedReadPolicy = append([]func(context.Context, nostr.Filter) (bool, string){}, func(context.Context, nostr.Filter) (bool, string) {
		return true, "restricted: test policy"
	})
	withAccounts(t, nostr.GeneratePrivateKey())

	rl := khatru.NewRelay()
	wireFeedReadPolicy(rl)
	url := gateRelay(t, rl, false)
	gateSeed(t, url, gateEvent(nostr.GeneratePrivateKey(), 1, nil))
	// A refused COUNT is answered with CLOSED, never a count.
	if n, closed := countOf(t, url, nostr.Filter{Kinds: []int{1}}); n != 0 || !strings.HasPrefix(closed, "restricted") {
		t.Fatalf("COUNT past the read policy: %d, closed %q; want refused", n, closed)
	}
}

func TestInboxUnscopedReadNeedsSignIn(t *testing.T) {
	a := nostr.GeneratePrivateKey()
	aPK, _ := nostr.GetPublicKey(a)
	b := nostr.GeneratePrivateKey()
	bPK, _ := nostr.GetPublicKey(b)
	withAccounts(t, aPK, bPK)
	stranger := nostr.GeneratePrivateKey()

	rl := khatru.NewRelay()
	rl.RejectFilter = append(rl.RejectFilter, inboxUnscopedReadGate)
	rl.RejectCountFilter = append(rl.RejectCountFilter, inboxUnscopedReadGate)
	url := gateRelay(t, rl, true)
	gateSeed(t, url, gateEvent(stranger, 7, nostr.Tags{{"p", aPK}}))
	gateSeed(t, url, gateEvent(stranger, 7, nostr.Tags{{"p", bPK}}))

	if got, reason := readResult(t, url, nostr.Filter{Kinds: []int{7}}, ""); len(got) != 0 || !strings.HasPrefix(reason, "auth-required:") {
		t.Fatalf("unscoped LAN read: %d events, closed %q; want refused", len(got), reason)
	}
	if _, reason := readResult(t, url, nostr.Filter{Kinds: []int{7}, Tags: nostr.TagMap{"p": {aPK}}}, ""); reason != "" {
		t.Fatalf("read naming account A: closed %q", reason)
	}
	if got, reason := readResult(t, url, nostr.Filter{Kinds: []int{7}}, a); reason != "" || len(got) != 2 {
		t.Fatalf("unscoped read signed in as A: %d events, closed %q", len(got), reason)
	}
	if n, closed := countOf(t, url, nostr.Filter{Kinds: []int{7}}); n != 0 || !strings.HasPrefix(closed, "auth-required:") {
		t.Fatalf("unscoped COUNT without sign-in: %d, closed %q; want auth-required", n, closed)
	}

	// One account: nothing to link, read as before.
	withAccounts(t, aPK)
	if _, reason := readResult(t, url, nostr.Filter{Kinds: []int{7}}, ""); reason != "" {
		t.Fatalf("one-account vault unscoped read: closed %q", reason)
	}
	if n, closed := countOf(t, url, nostr.Filter{Kinds: []int{7}}); n != 2 || closed != "" {
		t.Fatalf("one-account vault COUNT: %d, closed %q; want 2", n, closed)
	}
}

// countOf sends a COUNT and returns the number, or the CLOSED reason when the
// relay refused it.
func countOf(t *testing.T, url string, f nostr.Filter) (int, string) {
	t.Helper()
	return dialURL(t, url).count(f)
}

func TestFallbackPageEscapesFields(t *testing.T) {
	w := httptest.NewRecorder()
	renderFallbackPage(w, `<script>alert(1)</script>`, `"><img src=x onerror=alert(1)>`, "ws://x")
	body := w.Body.String()
	if strings.Contains(body, "<script>alert") || strings.Contains(body, "<img src=x") {
		t.Fatalf("relay page printed fields raw:\n%s", body)
	}
}
