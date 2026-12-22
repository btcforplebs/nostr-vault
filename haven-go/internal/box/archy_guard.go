package box

import (
	"container/list"
	"context"
	"encoding/base64"
	"encoding/json"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// ArchyConnMax is how many connections may be open with no paired device
// proven on them. One more closes the oldest, so a stranger who opens
// connections and sends nothing only pushes out their own. Connections with a
// paired device on them are not counted and never closed here.
const ArchyConnMax = 256

// connGuard keeps that count.
type connGuard struct {
	max int

	mu    sync.Mutex
	order *list.List // net.Conn, oldest first
	at    map[net.Conn]*list.Element
}

type guardConnKey struct{}

func newConnGuard(max int) *connGuard {
	return &connGuard{max: max, order: list.New(), at: map[net.Conn]*list.Element{}}
}

func (g *connGuard) protect(srv *http.Server) {
	srv.ConnContext = func(ctx context.Context, c net.Conn) context.Context {
		return context.WithValue(ctx, guardConnKey{}, c)
	}
	srv.ConnState = func(c net.Conn, s http.ConnState) {
		switch s {
		case http.StateNew:
			g.add(c)
		case http.StateClosed, http.StateHijacked:
			g.drop(c)
		}
	}
}

func (g *connGuard) add(c net.Conn) {
	g.mu.Lock()
	g.at[c] = g.order.PushBack(c)
	var oldest net.Conn
	if g.order.Len() > g.max {
		oldest = g.order.Remove(g.order.Front()).(net.Conn)
		delete(g.at, oldest)
	}
	g.mu.Unlock()
	if oldest != nil {
		oldest.Close()
	}
}

func (g *connGuard) drop(c net.Conn) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if e, ok := g.at[c]; ok {
		g.order.Remove(e)
		delete(g.at, c)
	}
}

// admit takes r's connection out of the count: a paired device is on it.
func (g *connGuard) admit(r *http.Request) {
	if c, ok := r.Context().Value(guardConnKey{}).(net.Conn); ok {
		g.drop(c)
	}
}

// signedBy reports whether r carries a fresh event signed by a device paired
// accepts. It only decides whose connection is kept in a flood. The engine
// checks every request in full.
func signedBy(r *http.Request, paired func(string) bool, now time.Time) bool {
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Nostr ")
	if !ok || len(token) > archyBodyMax {
		return false
	}
	token = strings.NewReplacer("-", "+", "_", "/", "=", "").Replace(strings.TrimSpace(token))
	raw, err := base64.RawStdEncoding.DecodeString(token)
	var ev nostr.Event
	if err != nil || json.Unmarshal(raw, &ev) != nil || (ev.Kind != 24242 && ev.Kind != httpAuthKind) {
		return false
	}
	if gap := now.Sub(ev.CreatedAt.Time()); gap > archyClockSkew || gap < -archyClockSkew {
		exp, err := strconv.ParseInt(tagValue(ev.Tags, "expiration"), 10, 64)
		if err != nil || exp < now.Unix() {
			return false
		}
	}
	if !isHex64(ev.PubKey) || !paired(ev.PubKey) || !ev.CheckID() {
		return false
	}
	ok, _ = ev.CheckSignature()
	return ok
}
