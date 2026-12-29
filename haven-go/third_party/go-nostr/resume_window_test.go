package nostr

import (
	"context"
	stdjson "encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	ws "github.com/coder/websocket"
)

// cuttingRelay sends each REQ it gets to reqs, and drops the connection right
// after the first one.
func cuttingRelay(t *testing.T) (string, chan Filter) {
	t.Helper()
	reqs := make(chan Filter, 8)
	var conns atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := ws.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer c.CloseNow()
		cut := conns.Add(1) == 1
		for {
			_, msg, err := c.Read(r.Context())
			if err != nil {
				return
			}
			var frame []stdjson.RawMessage
			var typ string
			if stdjson.Unmarshal(msg, &frame) != nil || len(frame) < 3 || stdjson.Unmarshal(frame[0], &typ) != nil || typ != "REQ" {
				continue
			}
			var f Filter
			stdjson.Unmarshal(frame[2], &f)
			reqs <- f
			if cut {
				return
			}
		}
	}))
	t.Cleanup(srv.Close)
	return "ws" + strings.TrimPrefix(srv.URL, "http"), reqs
}

func nextReq(t *testing.T, reqs chan Filter) Filter {
	t.Helper()
	select {
	case f := <-reqs:
		return f
	case <-time.After(10 * time.Second):
		t.Fatal("no REQ")
		return Filter{}
	}
}

// A subscription with a resume window asks for the whole window again when a
// dropped relay comes back; one without starts at the drop.
func TestResumeWindowAfterADrop(t *testing.T) {
	const window = 48 * time.Hour
	for _, tc := range []struct {
		name string
		opts []SubscriptionOption
		back time.Duration
	}{
		{"with", []SubscriptionOption{WithResumeWindow(window)}, window},
		{"without", nil, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			url, reqs := cuttingRelay(t)
			start := Timestamp(1000)
			go func() {
				for range NewSimplePool(ctx).SubManyNotifyEOSE(ctx, []string{url}, Filters{{Kinds: []int{1059}, Since: &start}}, nil, tc.opts...) {
				}
			}()
			if f := nextReq(t, reqs); f.Since == nil || *f.Since != start {
				t.Fatalf("first REQ since %v, want %v", f.Since, start)
			}
			f := nextReq(t, reqs)
			want := time.Now().Add(-tc.back)
			if f.Since == nil || f.Since.Time().Sub(want).Abs() > 30*time.Second {
				t.Fatalf("REQ after the drop asks since %v, want about %v", f.Since, want)
			}
		})
	}
}

// One relay's drop must not move where a relay still trying to connect starts.
func TestADropLeavesOtherRelaysTheirStart(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	url, reqs := cuttingRelay(t)
	// Answers nothing until the first relay has dropped and come back.
	late, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	dropped := make(chan struct{})
	got := make(chan Filter, 1)
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-dropped
		c, err := ws.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer c.CloseNow()
		_, msg, err := c.Read(r.Context())
		if err != nil {
			return
		}
		var frame []stdjson.RawMessage
		var f Filter
		if stdjson.Unmarshal(msg, &frame) == nil && len(frame) > 2 && stdjson.Unmarshal(frame[2], &f) == nil {
			got <- f
		}
		<-r.Context().Done()
	})}
	go srv.Serve(late)
	t.Cleanup(func() { srv.Close() })
	start := Timestamp(1000)
	go func() {
		for range NewSimplePool(ctx).SubMany(ctx, []string{url, "ws://" + late.Addr().String()}, Filters{{Kinds: []int{1}, Since: &start}}) {
		}
	}()
	nextReq(t, reqs)
	nextReq(t, reqs)
	close(dropped)
	if f := nextReq(t, got); f.Since == nil || *f.Since != start {
		t.Fatalf("the late relay was asked since %v, want %v", f.Since, start)
	}
}
