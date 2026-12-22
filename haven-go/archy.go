package main

// Archy mode (HAVEN_ARCHY=1, set by havend when NV_MODE=archy): the vault
// runs as an app on an Archipelago node, behind that node's own app gate.
// Contract: haven-go/ARCHY_CONTRACT.md.
//
// The gate forwards the LAN, the mesh, Tailscale and Tor to this vault from
// one address and names no client. So where a request comes from says
// nothing: loopback earns no trust, and every caller is a stranger until a
// paired device's own mesh key signs the request (or it carries a copy token
// such a device was given). The account key is never accepted.
//
// archyServer (archy_serve.go) is then the engine's whole port. The rules
// below are the few places shared code asks for the mode. Off, nothing here
// changes anything.

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"net"
	"net/http"
	"net/netip"
	"strings"

	"github.com/nbd-wtf/go-nostr"
)

// archyMode is set once, before the relays are made. Default off.
var archyMode bool

// archyFilesVerb is the t tag of a device token that opens /files.
const archyFilesVerb = "files"

// archyCopyKey marks a /copy/v2 request archyServer let through to the copy
// server, whose own signature and token checks decide (copyv2_server.go):
// the loopback test there means nothing behind the gate.
type archyCopyKey struct{}

func isArchyCopy(r *http.Request) bool {
	return archyMode && r.Context().Value(archyCopyKey{}) != nil
}

func markArchyCopy(r *http.Request) *http.Request {
	return r.WithContext(context.WithValue(r.Context(), archyCopyKey{}, true))
}

// archyAuthURL is the NIP-42 URL in Archy mode: ws://<vault ID><path>, a name
// that belongs to this vault alone. Never the Host header, and never an
// address anyone dials. Only /files signs in; everywhere else no AUTH can
// succeed, so an account key has nowhere to sign in.
func archyAuthURL(path string) string {
	id := meshOwnNpub()
	if id == "" || path != filesPath {
		return "http://" + meshAuthOff + ".invalid" + path
	}
	return "http://" + id + path
}

// archyTokenKey is the key a kind 24242 Authorization header names, "" when
// there is none. Nothing is verified here.
func archyTokenKey(r *http.Request) string {
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Nostr ")
	if !ok {
		return ""
	}
	raw, err := decodeNostrAuthToken(token)
	if err != nil {
		return ""
	}
	var ev nostr.Event
	if json.Unmarshal(raw, &ev) != nil || ev.Kind != 24242 {
		return ""
	}
	return strings.ToLower(ev.PubKey)
}

// archyDeviceAddr stands in for the address of an admitted device, made from
// its key (2001:db8::/32 is reserved: no real client has it). The relays'
// limits count per address, so each device gets its own, and it is never
// loopback.
func archyDeviceAddr(pubkey string) string {
	addr := [16]byte{0x20, 0x01, 0x0d, 0xb8}
	b, _ := hex.DecodeString(pubkey)
	copy(addr[4:], b)
	return net.JoinHostPort(netip.AddrFrom16(addr).String(), "0")
}
