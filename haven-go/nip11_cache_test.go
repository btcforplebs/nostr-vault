package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr/nip11"
)

func TestNIP11CacheSharesAndExpires(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	var mu sync.Mutex
	c := newNIP11Cache()
	c.now = func() time.Time { mu.Lock(); defer mu.Unlock(); return now }
	c.blocked = func(string) error { return nil }
	var calls atomic.Int32
	release := make(chan struct{})
	c.fetch = func(ctx context.Context, url string) (nip11.RelayInformationDocument, error) {
		calls.Add(1)
		<-release
		return nip11.RelayInformationDocument{URL: url, Name: "one"}, nil
	}

	var wg sync.WaitGroup
	for range 5 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if info, err := c.get(context.Background(), "wss://r.example/"); err != nil || info.Name != "one" {
				t.Errorf("get: %+v %v", info, err)
			}
		}()
	}
	time.Sleep(50 * time.Millisecond)
	close(release)
	wg.Wait()
	if n := calls.Load(); n != 1 {
		t.Fatalf("fetches = %d, want 1 shared", n)
	}
	if info, ok := c.peek("wss://r.example"); !ok || info.Name != "one" {
		t.Fatalf("peek: %+v %v", info, ok)
	}
	mu.Lock()
	now = now.Add(nip11TTL)
	mu.Unlock()
	if _, ok := c.peek("wss://r.example"); ok {
		t.Fatal("served past 24 h")
	}
	if _, err := c.get(context.Background(), "wss://r.example"); err != nil || calls.Load() != 2 {
		t.Fatalf("refetch after TTL: %v, calls %d", err, calls.Load())
	}
}

func TestNIP11CacheFailuresAreShortAndCallersCannotCancelIt(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	c := newNIP11Cache()
	c.now = func() time.Time { return now }
	c.blocked = func(string) error { return nil }
	var calls atomic.Int32
	slow := make(chan struct{})
	c.fetch = func(ctx context.Context, url string) (nip11.RelayInformationDocument, error) {
		calls.Add(1)
		<-slow
		return nip11.RelayInformationDocument{URL: url}, errors.New("down")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := c.get(ctx, "wss://f.example"); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled caller: %v", err)
	}
	close(slow) // the shared fetch still finishes on its own
	if _, err := c.get(context.Background(), "wss://f.example"); err == nil || err.Error() != "down" {
		t.Fatalf("shared fetch result: %v", err)
	}
	if calls.Load() != 1 {
		t.Fatalf("calls = %d", calls.Load())
	}
	now = now.Add(nip11FailTTL)
	c.get(context.Background(), "wss://f.example")
	if calls.Load() != 2 {
		t.Fatalf("failure kept past %s", nip11FailTTL)
	}
}

func TestNIP11CacheSkipsHeldRelays(t *testing.T) {
	c := newNIP11Cache()
	c.blocked = func(string) error { return errors.New("held") }
	c.fetch = func(context.Context, string) (nip11.RelayInformationDocument, error) {
		t.Fatal("fetched a held relay")
		return nip11.RelayInformationDocument{}, nil
	}
	if _, err := c.get(context.Background(), "wss://held.example"); err == nil {
		t.Fatal("no error for a held relay")
	}
	if len(c.entries) != 0 {
		t.Fatal("a hold was cached as a NIP-11 failure")
	}
}

func TestFetchNIP11(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Accept") != "application/nostr+json" {
			http.Error(w, "no", http.StatusNotAcceptable)
			return
		}
		if r.URL.Path == "/big" {
			w.Write([]byte(`{"name":"` + strings.Repeat("x", nip11MaxBody) + `"}`))
			return
		}
		w.Write([]byte(`{"name":"test","limitation":{"max_subscriptions":20,"max_limit":500,"auth_required":true}}`))
	}))
	defer srv.Close()
	ws := "ws" + strings.TrimPrefix(srv.URL, "http")
	info, err := fetchNIP11(context.Background(), ws)
	if err != nil {
		t.Fatal(err)
	}
	if info.Name != "test" || info.Limitation == nil || info.Limitation.MaxSubscriptions != 20 || !info.Limitation.AuthRequired {
		t.Fatalf("info = %+v", info)
	}
	if _, err := fetchNIP11(context.Background(), ws+"/big"); err == nil {
		t.Fatal("oversized document accepted")
	}
}
