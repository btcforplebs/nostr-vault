package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"net/url"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
	"golang.org/x/net/idna"
)

// Never Connect is one list for the whole device in the apps: the relays on
// any account's blocked relay list (NIP-51 kind 10006). The apps hold their
// own sockets to it; this holds the engine's.
//
//   - Connecting (the pools' dial gates, negentropy, blastr) and signing in
//     (signRelayAuth) go by the apps' own rule: the relay itself, or the whole
//     host and port when the entry has no path.
//   - The extra relays (extra_relays.go), which nobody chose, go by the host,
//     whatever the path or port.
//   - While it isn't known whether an account has a list, nothing is signed and
//     no extra relay asked. Connecting goes on: the lookup needs it.
//
// A relay that isn't blocked must not notice any of this. So the lookup starts
// with the engine, a sign-in waits for it, and what was refused because it
// failed is made up for once one succeeds (never_connect_lookup.go).

const (
	neverConnectFile   = "db/never_connect.json"
	neverConnectTTL    = 30 * time.Second // how long the stored lists are taken as read
	neverConnectNoList = 24 * time.Hour   // how long "no list" is believed
)

var (
	errSignInNeverConnect        = errors.New("on the Never Connect list")
	errSignInNeverConnectUnknown = errors.New("the Never Connect list could not be read")
)

type neverConnectLists struct {
	// ask is a lookup on the seed relays through the pool, first the one the
	// sign-ins wait for (nil: askSeeds and askUnsigned; tests set their own).
	ask, first neverConnectAsk
	seeds      func() []string

	mu     sync.Mutex
	ctx    context.Context // the relay cycle's
	fs     afero.Fs        // nil: noList is kept in memory only
	path   string
	noList map[string]int64        // account: when no seed relay had a list, all of them asked
	heard  map[string]time.Time    // account: when any last answered; holds to the end of the run
	found  map[string]*nostr.Event // lists from the seed relays, maybe not stored here

	at       time.Time // when the fields below were read
	accounts uintptr   // and for which accounts (mapID)
	entries  []string
	known    bool // every account has a list or is known to have none

	looking  chan struct{} // closed when the running lookup ends
	askAfter time.Time     // no lookup before this
	failed   int           // lookups that failed in a row
	refused  bool          // a sign-in was, for want of an answer
	late     chan struct{} // closed when a lookup answers after that
	running  sync.WaitGroup
}

// neverConnectAsk is a lookup, and whether any and all relays asked answered.
type neverConnectAsk func(ctx context.Context, f nostr.Filter) (found []*nostr.Event, answered, all bool)

func newNeverConnectLists() *neverConnectLists {
	return &neverConnectLists{
		seeds: importRelays, ctx: context.Background(), late: make(chan struct{}),
		noList: map[string]int64{}, heard: map[string]time.Time{}, found: map[string]*nostr.Event{},
	}
}

// neverConnect is the engine's one copy.
var neverConnect = newNeverConnectLists()

// open reads what an earlier start remembered, for the relay cycle ctx. Its
// path is made absolute now, as openSyncState's is.
func (n *neverConnectLists) open(ctx context.Context, appfs afero.Fs, file string) {
	path, err := filepath.Abs(file)
	if err != nil {
		path = file
	}
	noList := map[string]int64{}
	if raw, err := afero.ReadFile(appfs, path); err == nil {
		if err := json.Unmarshal(raw, &noList); err != nil || noList == nil {
			noList = map[string]int64{}
		}
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	n.ctx, n.fs, n.path, n.noList, n.at = ctx, appfs, path, noList, time.Time{}
	n.askAfter, n.failed, n.refused = time.Time{}, 0, false
	maps.DeleteFunc(n.heard, func(_ string, at time.Time) bool { return time.Since(at) >= neverConnectNoList })
}

// expire makes the next read go to the store.
func (n *neverConnectLists) expire() {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.at = time.Time{}
}

// noteSaved is the outbox's hook: a relay blocked just now counts at once.
func (n *neverConnectLists) noteSaved(_ context.Context, ev *nostr.Event) {
	if ev != nil && ev.Kind == nostr.KindBlockedRelayList {
		n.expire()
	}
}

func (n *neverConnectLists) askSeeds(ctx context.Context, f nostr.Filter) (found []*nostr.Event, answered, all bool) {
	if pool == nil {
		return nil, false, false
	}
	ctx, cancel := context.WithTimeout(ctx, accountRelayListTimeout)
	defer cancel()
	// One that is blocked never answers; it doesn't leave the rest in doubt.
	seeds := n.without(n.seeds())
	count := fetchAnswered(ctx, seeds, f, func(ev nostr.RelayEvent) { found = append(found, ev.Event) })
	return found, count > 0, count == len(seeds)
}

// neverConnectAccounts: every account on the device, the owner among them.
func neverConnectAccounts() []string {
	accounts := slices.Collect(maps.Keys(whitelist()))
	if o := config.OwnerPubKey; o != "" && !slices.Contains(accounts, o) {
		accounts = append(accounts, o)
	}
	return accounts
}

// newerNeverConnect puts ev in lists if it is the newest list of one of accounts.
func newerNeverConnect(lists map[string]*nostr.Event, accounts []string, ev *nostr.Event) {
	if ev == nil || ev.Kind != nostr.KindBlockedRelayList || !slices.Contains(accounts, ev.PubKey) {
		return
	}
	if cur := lists[ev.PubKey]; cur == nil || ev.CreatedAt > cur.CreatedAt {
		lists[ev.PubKey] = ev
	}
}

// storedNeverConnect is each account's list in the local store.
func storedNeverConnect(ctx context.Context, accounts []string) (map[string]*nostr.Event, error) {
	if outboxDB == nil {
		return nil, errors.New("no store")
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	ch, err := outboxDB.QueryEvents(ctx, nostr.Filter{Kinds: []int{nostr.KindBlockedRelayList}, Authors: accounts})
	if err != nil {
		return nil, err
	}
	lists := map[string]*nostr.Event{}
	for ev := range ch {
		newerNeverConnect(lists, accounts, ev)
	}
	return lists, ctx.Err()
}

// hasNoListLocked: every seed relay was asked lately and none had one.
func (n *neverConnectLists) hasNoListLocked(account string, now time.Time) bool {
	age := now.Sub(time.Unix(n.noList[account], 0))
	return age >= 0 && age < neverConnectNoList
}

func (n *neverConnectLists) hasNoList(account string) bool {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.hasNoListLocked(account, time.Now())
}

// lookUp is each account's list, asked for on the seed relays (through the
// pool, which signs in to the owner's) when it isn't stored. False when it
// can't tell whether there is one.
func (n *neverConnectLists) lookUp(ctx context.Context, accounts []string) (map[string]*nostr.Event, bool) {
	ask := n.ask
	if ask == nil {
		ask = n.askSeeds
	}
	return n.lookUpWith(ctx, accounts, ask)
}

func (n *neverConnectLists) lookUpWith(ctx context.Context, accounts []string, ask neverConnectAsk) (map[string]*nostr.Event, bool) {
	lists, err := storedNeverConnect(ctx, accounts)
	if err != nil {
		return nil, false
	}
	now := time.Now()
	var unknown []string
	n.mu.Lock()
	for _, account := range accounts {
		if lists[account] == nil && !n.hasNoListLocked(account, now) {
			unknown = append(unknown, account)
		}
	}
	n.mu.Unlock()
	if len(unknown) == 0 {
		return lists, ctx.Err() == nil
	}
	found, answered, all := ask(ctx, nostr.Filter{Kinds: []int{nostr.KindBlockedRelayList}, Authors: unknown})
	if !answered {
		return nil, false
	}
	for _, ev := range found {
		newerNeverConnect(lists, unknown, ev)
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	for _, account := range unknown {
		n.heard[account] = now
		if lists[account] != nil {
			n.found[account] = lists[account]
		} else if all {
			n.noList[account] = now.Unix()
		}
	}
	n.saveLocked()
	n.at = time.Time{}
	return lists, ctx.Err() == nil
}

func (n *neverConnectLists) saveLocked() {
	if n.fs == nil {
		return
	}
	accounts := neverConnectAccounts()
	maps.DeleteFunc(n.noList, func(account string, _ int64) bool { return !slices.Contains(accounts, account) })
	raw, err := json.Marshal(n.noList)
	if err == nil {
		err = writeExtraFile(n.fs, n.path, raw)
	}
	if err != nil {
		slog.Error("🚫 could not save which accounts have no Never Connect list", "error", err)
	}
}

// read is every entry on the device's list, and whether that is all of them.
// It asks no relay.
func (n *neverConnectLists) read() (entries []string, known bool) {
	n.mu.Lock()
	defer n.mu.Unlock()
	id := mapID(whitelist())
	if id == n.accounts && !n.at.IsZero() && time.Since(n.at) < neverConnectTTL {
		return n.entries, n.known
	}
	accounts := neverConnectAccounts()
	lists, err := storedNeverConnect(context.Background(), accounts)
	if err != nil {
		if id != n.accounts {
			return nil, false
		}
		return n.entries, false // what was blocked stays blocked
	}
	now := time.Now()
	known = true
	for _, account := range accounts {
		if _, heard := n.heard[account]; !heard && n.hasNoListLocked(account, now) {
			n.heard[account] = time.Unix(n.noList[account], 0) // no waiting for it again in mid-run
		}
		_, heard := n.heard[account]
		if heard {
			newerNeverConnect(lists, accounts, n.found[account])
		}
		if lists[account] == nil && !heard {
			known = false
		}
	}
	entries = neverConnectEntries(lists)
	if !slices.Equal(entries, n.entries) {
		nostr.RetryAutoAuthFailures() // one just unblocked may sign in on an open socket
	}
	n.at, n.accounts, n.entries, n.known = now, id, entries, known
	return entries, known
}

func neverConnectEntries(lists map[string]*nostr.Event) []string {
	var out []string
	for _, ev := range lists {
		for t := range ev.Tags.FindAll("relay") {
			out = append(out, t[1])
		}
	}
	slices.Sort(out)
	return slices.Compact(out)
}

// neverConnectHost: raw's host is that of one of entries.
func neverConnectHost(entries []string, raw string) bool {
	host := extraRelayHost(raw)
	return slices.ContainsFunc(entries, func(e string) bool { return extraRelayHost(e) == host })
}

// neverConnectLocal: never blocked, as in the apps (a var for tests' loopback
// relays). The vault's own sockets and the mesh live there.
var neverConnectLocal = func(raw string) bool { return isLocalRelayURL(raw) || isFipsRelayKey(raw) }

// relayHostNames turns bücher.example into xn--bcher-kva.example, the one name
// both spellings lead to.
var relayHostNames = idna.New(idna.MapForLookup(), idna.StrictDomainName(false))

// oneRelaySpelling is raw normalised, without a user name and with its host in
// ASCII, neither of which NormalizeURL can read.
func oneRelaySpelling(raw string) string {
	raw = strings.TrimSpace(raw)
	scheme, rest, ok := strings.Cut(raw, "://")
	if !ok {
		scheme, rest = "wss", raw
	}
	path := ""
	if i := strings.IndexAny(rest, "/?#"); i >= 0 {
		rest, path = rest[:i], rest[i:]
	}
	host := rest[strings.LastIndex(rest, "@")+1:]
	plain := !strings.ContainsFunc(host, func(r rune) bool { return r > unicode.MaxASCII })
	if plain && host == rest {
		return nostr.NormalizeURL(raw)
	}
	if !plain {
		name, port, _ := strings.Cut(host, ":")
		if ascii, err := relayHostNames.ToASCII(name); err == nil {
			host = ascii
			if port != "" {
				host += ":" + port
			}
		}
	}
	return nostr.NormalizeURL(scheme + "://" + host + path)
}

// neverConnectRelay is raw as the apps compare it: host and port, and path.
func neverConnectRelay(raw string) (authority, path string) {
	u, err := url.Parse(oneRelaySpelling(raw))
	host := extraRelayHost(raw)
	if err != nil || host == "" {
		return "", ""
	}
	if p := u.Port(); p != "" && !(p == "443" && u.Scheme == "wss") {
		host += ":" + p
	}
	return host, strings.TrimRight(u.Path, "/")
}

// blocks: the engine may not connect to raw.
func (n *neverConnectLists) blocks(raw string) bool {
	if neverConnectLocal(raw) {
		return false
	}
	entries, _ := n.read()
	if len(entries) == 0 {
		return false
	}
	authority, path := neverConnectRelay(raw)
	return authority != "" && slices.ContainsFunc(entries, func(e string) bool {
		a, p := neverConnectRelay(e)
		return a == authority && (p == "" || p == path)
	})
}

func (n *neverConnectLists) dialErr(raw string) error {
	if n.blocks(raw) {
		return fmt.Errorf("%s is on the Never Connect list", nostr.NormalizeURL(raw))
	}
	return nil
}

// without is relays less those the engine may not connect to.
func (n *neverConnectLists) without(relays []string) []string {
	if !slices.ContainsFunc(relays, n.blocks) {
		return relays
	}
	return slices.DeleteFunc(slices.Clone(relays), n.blocks)
}
