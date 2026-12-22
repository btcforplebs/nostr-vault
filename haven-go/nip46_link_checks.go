package main

import (
	"context"
	"fmt"
	"net/url"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip46"
)

// Checks on a NIP-46 login from Tron's Clave FIPS audit (2026-12-17,
// N2-N6), used by nip46Login in cshared.go.

// nip46LinkProblem is why a bunker link must not be dialed, or "".
//
// A link that still carries a FIPS part is a FIPS link the app could not
// parse: the apps rewrite every FIPS link to its loopback mesh path and drop
// fips, fips_addr and fips_port (BunkerURI.withMeshRelay,
// FipsSignerLink.kt). Its relay= must not be dialed instead (N6).
func nip46LinkProblem(relays []string, q url.Values) string {
	for k := range q {
		switch strings.ToLower(strings.TrimSpace(k)) {
		case "fips", "fips_addr", "fips_port":
			return "broken FIPS signer link"
		}
	}
	if len(relays) == 0 {
		return "no relay in bunker link"
	}
	return ""
}

// nip46ConnectProblem refuses a connect answer NIP-46 does not define: with
// a secret in play it is "ack" or the secret echoed back, and anything else
// did not come from the signer we paired with (N3). It used to be logged
// and accepted.
func nip46ConnectProblem(result, secret string) string {
	if nip46ConnectConfirmed(result, secret) {
		return ""
	}
	return "the signer's connect answer did not match this link"
}

// nip46IsMeshLink: the app reached this signer over the FIPS mesh (mesh=1).
func nip46IsMeshLink(q url.Values) bool { return q.Get("mesh") == "1" }

// nip46NewBunker is nip46.NewBunker; a mesh signer (Clave FIPS) answers in
// NIP-44 only, so on that path a NIP-04 answer is refused (N4).
func nip46NewBunker(ctx context.Context, clientSK, target string, relays []string, pool *nostr.SimplePool, onAuth func(string), q url.Values) *nip46.BunkerClient {
	b := nip46.NewBunker(ctx, clientSK, target, relays, pool, onAuth)
	if nip46IsMeshLink(q) {
		b.DisableNIP04()
	}
	return b
}

// nip46ConnectLogLine says how many relays, never which: a mesh link's relay
// is the loopback URL whose path is the token that keeps other apps out (N2).
func nip46ConnectLogLine(target string, relays []string, secret string, background bool, wait time.Duration) string {
	return fmt.Sprintf("NIP46ConnectC: sending connect RPC to %s via %d relay(s) (secret=%d chars, background=%v, wait=%v)",
		shortKey(target), len(relays), len(secret), background, wait)
}

// nip46UserPubkey is the signer's get_public_key answer, refused when it is
// not a pubkey, before a session is stored under it (N5).
func nip46UserPubkey(ctx context.Context, b *nip46.BunkerClient) (string, error) {
	pk, err := b.GetPublicKey(ctx)
	if err != nil {
		return "", err
	}
	if !nostr.IsValidPublicKey(pk) {
		return "", fmt.Errorf("the signer's public key answer is not a public key")
	}
	return pk, nil
}

func shortKey(k string) string {
	if len(k) > 8 {
		return k[:8]
	}
	return k
}
