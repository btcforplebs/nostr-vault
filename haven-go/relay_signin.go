package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/url"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The engine's own NIP-42 sign-in (twin of the apps' RelayAuthResponder,
// #2807 web / #2808 Android). The engine's import, catch-up and the copy of
// each post (blastr) dial relays on their own sockets; a paid relay in the
// owner's own list asks those sockets to AUTH and refused every REQ and
// EVENT, because nothing here answered (Tao, #2808).
//
// Rules (Logen, via Tod):
//   - Only relays in the owner's own lists: the Write list (relays_blastr.json),
//     the DM list (relays_dm.json), and the owner's newest stored kind 10002
//     (read and write) and kind 10050. Look-up and import-only seeds and other
//     people's relays are never signed in to.
//   - Only public wss:// relays: never a Vault of the owner's (LAN, loopback,
//     DESKTOP_VAULT_URLS), never a .fips mesh address. The mesh never uses
//     the account key.
//   - Never a relay on the device's Never Connect list, and none at all while
//     that list can't be read (never_connect.go).
//   - Only with the owner's key, which the app hands over with
//     SetRelaySignInKeyC when the owner's key is in the app. A bunker account,
//     a read-only npub or a box has none: the relay is marked
//     "needs-sign-in", and nothing is signed.
//   - One AUTH per connection, then the refused REQ or EVENT is sent once
//     more (go-nostr relay_autoauth.go). A relay that refuses the AUTH is not
//     asked again this engine run, until a key is handed over again.
//
// The signing key: the account key of the vault's owner (config.OwnerPubKey),
// never the engine's own files key (files_backfill.go) and never a mesh or
// device key. A key whose public key isn't the owner's is not used.

var (
	errSignInNotOwnRelay = errors.New("not one of the owner's relays")
	errSignInNoKey       = errors.New("the owner's key is not in the engine (bunker, read-only or box)")
	errSignInWrongKey    = errors.New("the key handed over is not the owner's")
	errSignInGaveUp      = errors.New("refused sign-in earlier this run")
	errSignInNoChallenge = errors.New("the relay sent no challenge")
)

// relaySignInKey: the owner's secret key, hex; empty without one. Memory only.
var relaySignInKey atomic.Pointer[string]

// setRelaySignInKey keeps sk (hex) for the sign-in; "" forgets it. The same
// key again clears the refusals, as the apps' Sign in now does; any other
// change (a new key, a key removed, an owner switch) empties the status book,
// which outlives StartRelayC, so no relay keeps a "refused" or "signed-in"
// earned under the old key. Either way open connections may sign in again.
func setRelaySignInKey(sk string) error {
	if sk != "" && !validSecretKeyHex(sk) {
		relaySignInKey.Store(nil)
		relaySignIns.reset()
		return errors.New("invalid secret key")
	}
	old := ""
	if p := relaySignInKey.Load(); p != nil {
		old = *p
	}
	if sk == "" {
		relaySignInKey.Store(nil)
	} else {
		relaySignInKey.Store(&sk)
	}
	if sk != "" && sk == old {
		relaySignIns.forgetRefusals()
	} else {
		relaySignIns.reset()
	}
	// Open sockets whose one sign-in failed (no key yet, refused) try again
	// on their next refused REQ or EVENT, not only after a reconnect.
	nostr.RetryAutoAuthFailures()
	return nil
}

// relaySignInPublicKey: the key relaySignInOwnKey would check a URL with
// (a var so a test's fake relay on ws://127.0.0.1 can count as public).
var relaySignInPublicKey = func(raw string) (string, bool) {
	key, ok := outboxRelayKey(raw)
	if !ok || isFipsRelayKey(key) {
		return "", false
	}
	return key, true
}

// isFipsRelayKey: key (an outboxRelayKey) is a mesh address. The hostname is
// parsed, so a port ("wss://abc.fips:443") or a trailing dot can't hide it;
// the mesh never gets the account key.
func isFipsRelayKey(key string) bool {
	u, err := url.Parse(key)
	if err != nil {
		return true
	}
	host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
	return host == "fips" || strings.HasSuffix(host, ".fips")
}

// relaySignInOwnKey is url's list key when it is one of the owner's own
// public relays, and not one of their Vaults.
func relaySignInOwnKey(ctx context.Context, raw string) (string, bool) {
	if strings.Contains(raw, "?") {
		return "", false // a token or ?pulled=1: another of the owner's devices
	}
	key, ok := relaySignInPublicKey(raw)
	if !ok {
		return "", false
	}
	for _, v := range config.DesktopVaultURLs {
		if k, ok := relaySignInPublicKey(v); ok && k == key {
			return "", false
		}
	}
	return key, slices.Contains(ownSignInRelays(ctx), key)
}

// ownSignInRelays: the owner's own relay lists, as list keys.
func ownSignInRelays(ctx context.Context) []string {
	var out []string
	add := func(raw string) {
		if k, ok := relaySignInPublicKey(raw); ok && !slices.Contains(out, k) {
			out = append(out, k)
		}
	}
	for _, r := range fileBlastrRelays() {
		add(r)
	}
	for _, r := range dmRelays() {
		add(r)
	}
	for _, r := range ownerStoredRelayLists(ctx) {
		add(r)
	}
	return out
}

const ownerRelayListsTTL = 30 * time.Second

var ownerRelayLists struct {
	sync.Mutex
	at     time.Time
	relays []string
}

// ownerStoredRelayLists: every relay in the owner's newest stored kind 10002
// (read and write) and kind 10050, cached for ownerRelayListsTTL.
func ownerStoredRelayLists(ctx context.Context) []string {
	owner := config.OwnerPubKey
	if owner == "" || outboxDB == nil {
		return nil
	}
	ownerRelayLists.Lock()
	defer ownerRelayLists.Unlock()
	if !ownerRelayLists.at.IsZero() && time.Since(ownerRelayLists.at) < ownerRelayListsTTL {
		return ownerRelayLists.relays
	}
	qctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	newest := map[int]*nostr.Event{}
	ch, err := outboxDB.QueryEvents(qctx, nostr.Filter{
		Kinds: []int{nostr.KindRelayListMetadata, nostr.KindDMRelayList}, Authors: []string{owner},
	})
	if err != nil {
		return ownerRelayLists.relays
	}
	for ev := range ch {
		if ev != nil && ev.PubKey == owner && (newest[ev.Kind] == nil || ev.CreatedAt > newest[ev.Kind].CreatedAt) {
			newest[ev.Kind] = ev
		}
	}
	var relays []string
	for kind, tagName := range map[int]string{nostr.KindRelayListMetadata: "r", nostr.KindDMRelayList: "relay"} {
		if ev := newest[kind]; ev != nil {
			for _, tag := range ev.Tags {
				if len(tag) >= 2 && tag[0] == tagName {
					relays = append(relays, tag[1])
				}
			}
		}
	}
	ownerRelayLists.at, ownerRelayLists.relays = time.Now(), relays
	return relays
}

// forgetOwnerRelayLists drops the cached lists (tests).
func forgetOwnerRelayLists() {
	ownerRelayLists.Lock()
	defer ownerRelayLists.Unlock()
	ownerRelayLists.at, ownerRelayLists.relays = time.Time{}, nil
}

// signRelayAuth is WithAutoAuth.Sign: the kind 22242 for one of the owner's
// relays, signed with the owner's key, or the reason it isn't.
func signRelayAuth(ctx context.Context, url string, ev *nostr.Event) error {
	if ev.Kind != nostr.KindClientAuthentication || ev.Content != "" {
		return fmt.Errorf("not an AUTH event (kind %d)", ev.Kind)
	}
	key, own := relaySignInOwnKey(ctx, url)
	if !own {
		return errSignInNotOwnRelay
	}
	sk := ""
	if p := relaySignInKey.Load(); p != nil {
		sk = *p
	}
	if sk == "" { // before the refusals: with no key it needs sign-in, whatever an old key earned
		relaySignIns.mark(key, relaySignInNeeded, "")
		return errSignInNoKey
	}
	if relaySignIns.refused(key) {
		return errSignInGaveUp
	}
	if c := ev.Tags.Find("challenge"); len(c) < 2 || c[1] == "" {
		return errSignInNoChallenge
	}
	if pk, err := nostr.GetPublicKey(sk); err != nil || config.OwnerPubKey == "" || pk != config.OwnerPubKey {
		relaySignIns.mark(key, relaySignInNeeded, "")
		return errSignInWrongKey
	}
	if err := neverConnect.signIn(ctx, url); err != nil {
		return err
	}
	relaySignIns.mark(key, relaySignInAsked, "")
	return ev.Sign(sk)
}

// relayAuthDone is WithAutoAuth.Done: what the connection's sign-in came to.
func relayAuthDone(url string, err error) {
	key, ok := relaySignInPublicKey(url)
	if !ok {
		return
	}
	switch {
	case err == nil:
		relaySignIns.mark(key, relaySignInOK, "")
		log.Println("🔑 signed in to", key)
	case errors.Is(err, errSignInNotOwnRelay), errors.Is(err, errSignInNoKey), errors.Is(err, errSignInWrongKey),
		errors.Is(err, errSignInGaveUp), errors.Is(err, errSignInNoChallenge),
		errors.Is(err, errSignInNeverConnect), errors.Is(err, errSignInNeverConnectUnknown):
		// Nothing was sent; signRelayAuth marked what needs marking.
	case strings.HasPrefix(err.Error(), "msg: "):
		reason := strings.TrimPrefix(err.Error(), "msg: ")
		relaySignIns.mark(key, relaySignInRefused, reason)
		log.Println("🚫 sign-in refused by", key+":", reason)
	default:
		// No answer (timeout, dropped socket): not a refusal; the next connection may try once.
		relaySignIns.mark(key, relaySignInAsked, err.Error())
	}
}

// enginePoolRelayOptions: the relay options every engine pool dials with.
func enginePoolRelayOptions() nostr.PoolOption {
	return poolOptions{
		nostr.WithRelayOptions(
			nostr.WithRequestHeader{"User-Agent": []string{config.UserAgent}},
			nostr.WithAutoAuth{Sign: signRelayAuth, Done: relayAuthDone},
		),
		// Every relay list any engine socket receives goes to the directory.
		relayDirectoryCapture(),
	}
}
