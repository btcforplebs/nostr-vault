package box

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"math/rand/v2"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// ArchyConnMax is how many connections may be open with no paired device
// proven on them. One more closes one of them, picked at random: in a flood
// nobody can hold them all, and the owner at the setup page or a device about
// to sign keeps a fair chance on every try (closing the oldest would cut
// whoever is slowest, each time). Connections with a paired device on them
// are not counted and never closed here.
const ArchyConnMax = 2048

// connGuard keeps that count.
type connGuard struct {
	max int

	mu   sync.Mutex
	open []net.Conn
	at   map[net.Conn]int // its place in open
}

type guardConnKey struct{}

func newConnGuard(max int) *connGuard {
	return &connGuard{max: max, at: map[net.Conn]int{}}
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
	g.at[c] = len(g.open)
	g.open = append(g.open, c)
	var out net.Conn
	if len(g.open) > g.max {
		out = g.open[rand.IntN(len(g.open))]
		g.remove(out)
	}
	g.mu.Unlock()
	if out != nil {
		out.Close()
	}
}

func (g *connGuard) drop(c net.Conn) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.remove(c)
}

// remove takes c out, the last one into its place. Caller holds g.mu.
func (g *connGuard) remove(c net.Conn) {
	i, ok := g.at[c]
	if !ok {
		return
	}
	last := len(g.open) - 1
	g.open[i] = g.open[last]
	g.at[g.open[i]] = i
	g.open[last] = nil
	g.open = g.open[:last]
	delete(g.at, c)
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
