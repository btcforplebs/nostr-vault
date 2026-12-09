package main

import (
	"context"
	"net"
	"net/http"
	"net/url"
	"strings"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// Read gates for the two routes a LAN peer can reach with no AUTH. The Mac
// app and standalone haven listen on 0.0.0.0, so "only this machine can
// reach it" does not hold there.

// directLoopbackConn reports whether ctx's connection comes from this
// machine with no front door naming another client: the app talking to its
// own relay. Behind havend, proxyAware has already put the real client in
// RemoteAddr, so a LAN or mesh client never looks like loopback here.
func directLoopbackConn(ctx context.Context) bool {
	if ownerStream(ctx) {
		return true
	}
	ws := khatru.GetConnection(ctx)
	if ws == nil || ws.Request == nil || isMeshConn(ctx) {
		return false
	}
	host, _, err := net.SplitHostPort(ws.Request.RemoteAddr)
	if err != nil {
		return false
	}
	ip := net.ParseIP(host)
	if ip == nil || !ip.IsLoopback() {
		return false
	}
	return !forwardedRequest(ws.Request)
}

// forwardedRequest reports whether a loopback request came through a front
// door other than havend (havend's clients were already swapped in by
// proxyAware): a standalone haven behind its own nginx or Caddy, a Cloudflare
// tunnel, or a Tor .onion sees every outside client as 127.0.0.1. Such a door
// names a hop off this machine (relayFromThisMachine, viaProxy), keeps the
// public Host (a .onion, a domain: loopbackHost), or passes on a browser's
// non-loopback Origin. The app's own client dials ws://127.0.0.1 or
// ws://localhost and sends none of these. Same tests as the blob gate
// (relayOwnApp), except a loopback Origin is allowed: the desktop web build
// reads /feed from its own engine.
//
// Behind havend (behindProxy) viaProxy is skipped: havend's EngineProxy adds
// X-Forwarded-Host and X-Forwarded-Proto to every request, the box's own
// window included, and overwrites whatever the client sent. proxyAware has
// already put the real client in RemoteAddr, and the Host and Origin tests
// below still refuse a LAN browser or a rebinding page.
func forwardedRequest(r *http.Request) bool {
	if !relayFromThisMachine(r) || (!behindProxy && viaProxy(r)) || !loopbackHost(r.Host) {
		return true
	}
	if o := strings.TrimSpace(r.Header.Get("Origin")); o != "" && o != "null" {
		u, err := url.Parse(o)
		if err != nil || !loopbackHost(u.Host) {
			return true
		}
	}
	return false
}

// mustBeAuthedReader refuses a read unless the connection has signed in
// (NIP-42) as one of the vault's own accounts.
func mustBeAuthedReader(ctx context.Context) (bool, string) {
	pk := khatru.GetAuthed(ctx)
	if pk == "" {
		return true, "auth-required: sign in to read this relay"
	}
	if !isPrivateReader(pk) {
		return true, "restricted: you must be whitelisted to query this relay"
	}
	return false, ""
}

// feedLANReadGate: /feed holds the follows' notes (and so the follow
// list). This machine's app reads it freely, as before; anyone else signs in
// as a vault account first. The box's front door passes websocket upgrades
// straight through, so behind it the same rule holds: proxyAware has put the
// real client in RemoteAddr, and only havend's own calls look like loopback.
func feedLANReadGate(ctx context.Context, _ nostr.Filter) (bool, string) {
	if directLoopbackConn(ctx) {
		return false, ""
	}
	return mustBeAuthedReader(ctx)
}

// wireFeedReadPolicy gives /feed its read rules, for REQ and COUNT alike.
func wireFeedReadPolicy(rl *khatru.Relay) {
	rules := append([]func(context.Context, nostr.Filter) (bool, string){feedLANReadGate}, feedReadPolicy...)
	rl.RejectFilter = append(rl.RejectFilter, rules...)
	rl.RejectCountFilter = append(rl.RejectCountFilter, rules...)
}

// inboxUnscopedReadGate: on a vault with several accounts, an /inbox read
// that names none of them in #p returns events for all of them at once,
// which tells the reader which accounts share this vault. Such a read needs
// a NIP-42 sign-in as a vault account, unless it comes from this machine's
// own app. A read that names an account is narrowed to it (scopeInboxQuery).
func inboxUnscopedReadGate(ctx context.Context, filter nostr.Filter) (bool, string) {
	own := whitelist()
	if len(own) < 2 {
		return false, ""
	}
	for _, pk := range filter.Tags["p"] {
		if _, ok := own[pk]; ok {
			return false, ""
		}
	}
	if directLoopbackConn(ctx) {
		return false, ""
	}
	return mustBeAuthedReader(ctx)
}
