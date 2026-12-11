package main

import (
	"context"
	"log"
	"net/netip"
	"net/url"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The feed sync reads each follow where they post (Logen 2026-11-08): the
// follows' own write relays (NIP-65 outbox), not only the owner's relays.
// Since lane E3 (relay loading plan) the plan is the Router's posts route
// (relay_router.go, docs/relay-loading/vectors.json "router.posts"): each
// follow is asked on 2 of their own usable relays, one of the owner's on
// their list counting as one, at most 20 extra relays, picked greedily, and
// each extra relay is asked only for the follows it was picked for. Relays
// are normalised keys. Index-only and dead relays never count, and neither
// does a relay the status book holds (refused, rate-limited, in backoff). A
// follow with no relay list is read from the owner's relays alone: there is
// no hidden fallback relay. The follows' relay lists come from the relay
// directory (relay_directory.go), not a cache of this file's own.

// feedOutboxMaxExtra: extra relays a round may ask on top of the owner's,
// the apps' followingMaxExtraRelays.
const feedOutboxMaxExtra = routerPostsMaxExtra

// feedOutboxCoverage: how many of a follow's own relays are asked for them,
// the apps' followingCoverage.
const feedOutboxCoverage = routerPostsCoverage

// feedOutboxPullWorkers: extra relays read at once. One after another, a
// cap of 20 made a round about 2.5x longer than the old 8 (Tron, #3466).
const feedOutboxPullWorkers = 4

// feedOutboxListsWait bounds how long a round waits for the directory to
// fetch the lists it doesn't hold yet.
const feedOutboxListsWait = 30 * time.Second

// relayUnavailable: the status book holds key now (refused, rate-limited,
// unreachable backoff). The Router leaves it out.
func relayUnavailable(key string) bool { return relayStatuses.blocked(key) != nil }

// followWriteRelays is each follow's write relays from the relay directory
// (a follow with a 10002 is in the map, even when nothing in it is usable;
// one with none is not). The directory fetches what it lacks, one batched
// REQ per 500 to the owner's read relays and the indexers.
func followWriteRelays(ctx context.Context, follows []string, _ []string) map[string][]string {
	ctx, cancel := context.WithTimeout(ctx, feedOutboxListsWait)
	defer cancel()
	lists := relayDir.Get(ctx, follows)
	out := make(map[string][]string, len(lists))
	for pk, l := range lists {
		if l.Write != nil {
			out[pk] = l.Write
		}
	}
	log.Printf("📚 feed outbox: relay lists for %d of %d follows", len(out), len(follows))
	return out
}

// feedOutboxPlan is the Router's posts route for the follows: extra relay
// key → the follows to ask it for (sorted).
func feedOutboxPlan(follows []string, writeRelays map[string][]string, feedRelays []string, coverage, maxExtra int) map[string][]string {
	env := feedOutboxEnv(writeRelays, feedRelays)
	feedOutboxLastEnv.Store(&env)
	return routePosts(env, follows, postsOptions{Coverage: coverage, MaxExtra: maxExtra}).Extra
}

func feedOutboxEnv(writeRelays map[string][]string, feedRelays []string) routeEnv {
	lists := make(map[string]RelayLists, len(writeRelays))
	for pk, w := range writeRelays {
		lists[pk] = RelayLists{Pubkey: pk, Write: w}
	}
	return routeEnv{OwnRead: feedRelays, Lists: lists, Unavailable: relayUnavailable}
}

// outboxRelayKey: `wss://Host/` and `wss://host` are one relay. Only public
// wss relays by hostname qualify, as in the apps' normalizedKey: no ws://, no
// IP literal of any kind (v4, v6, or the short and hex forms a resolver may
// still read as an address, like 127.1 or 0x7f.1), no dotless name, and no
// localhost, .local, .onion or other private-use name. A follow's relay list
// must not make the vault dial an address its author picks: the LAN, CGNAT
// (100.64/10, Tailscale), link-local (169.254/16, fe80::/10) or the box
// itself (health audit Tron §5, 2026-11-08). A hostname that resolves to a
// private address is not caught here.
func outboxRelayKey(raw string) (string, bool) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || strings.ToLower(u.Scheme) != "wss" {
		return "", false
	}
	host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
	if !publicRelayHost(host) {
		return "", false
	}
	port := ""
	if p := u.Port(); p != "" {
		port = ":" + p
	}
	return "wss://" + host + port + strings.TrimSuffix(u.Path, "/"), true
}

// privateUseSuffixes are names that never reach the public internet. .fips
// is the mesh: a follow's .fips relay is not a public outbox relay, and the
// owner's own .fips Write relay is reached over the mesh, never the pool.
var privateUseSuffixes = []string{".localhost", ".local", ".onion", ".fips", ".internal", ".lan", ".home", ".home.arpa", ".corp", ".intranet", ".private", ".test", ".invalid", ".arpa"}

func publicRelayHost(host string) bool {
	if host == "" || !strings.Contains(host, ".") || strings.ContainsAny(host, ":%[]") {
		return false // dotless names, and IPv6 literals (url.Hostname strips the brackets)
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return false
	}
	for _, s := range privateUseSuffixes {
		if strings.HasSuffix(host, s) {
			return false
		}
	}
	// A public top-level domain is never numeric: "127.1", "10.0.0.010", "0x7f.1"
	// and "1.2.3.4" all end in one and some resolvers read them as addresses.
	tld := host[strings.LastIndex(host, ".")+1:]
	if tld == "" || strings.Trim(tld, "0123456789") == "" || strings.HasPrefix(tld, "0x") {
		return false
	}
	return true
}

// pullFeedOutbox asks each extra relay of the plan for its own follows only:
// the rare kinds since that relay's own rare mark (feedsync_rare.go), then
// the common kinds since commonSince
// (paged, as the owner's relays' fallback pull). True unless one of them
// stopped partway and may still hold the watermark (stepShortStreaks, the
// same #1721 escape as the owner's relays, in its own shortRounds).
//
// A follow's relay that never answers is skipped, not counted against the
// round: dead relays in follows' lists are common, and one of them used to
// keep every round incomplete, so each hourly round re-read the whole
// window from every relay (#1843 regression, health audit B1 2026-11-08).
func pullFeedOutbox(ctx context.Context, plan map[string][]string, rare *feedRareRound, commonSince nostr.Timestamp, publish func(*nostr.Event), shortRounds map[string]int) bool {
	asked := map[string]bool{}
	authorsAsked := map[string]map[string]bool{}
	held, failed := pullFeedOutboxPass(ctx, plan, rare, true, commonSince, publish, shortRounds, asked, authorsAsked)
	// The Router re-plans the follows held or silent relays carried
	// (vectors "planner.replan"), once a round: every failed relay left
	// out, and a relay already asked is asked again only for follows it
	// wasn't asked for (replanFailed).
	if env := feedOutboxLastEnv.Load(); env != nil && len(failed) > 0 && ctx.Err() == nil {
		again, unreached := replanFailed(*env, failed, authorsAsked, postsOptions{Coverage: feedOutboxCoverage, MaxExtra: feedOutboxMaxExtra})
		if len(again) > 0 {
			log.Println("📚 feed outbox: re-planned onto", len(again), "relays")
			// The re-plan pass asks only the carried follows, so it reads
			// rare kinds from each relay's mark but never moves it (Tron,
			// #3516 should-fix 8).
			h, failed2 := pullFeedOutboxPass(ctx, again, rare, false, commonSince, publish, shortRounds, asked, authorsAsked)
			if h {
				held = true
			}
			for _, as := range failed2 {
				unreached = append(unreached, as...)
			}
		}
		if unreached = sortedUnique(unreached); len(unreached) > 0 {
			log.Printf("📚 feed outbox: %d follows unreached this round (%d relays failed)", len(unreached), len(failed))
		}
	}
	if ctx.Err() != nil {
		return false
	}
	for key := range shortRounds {
		if !asked[key] {
			delete(shortRounds, key)
		}
	}
	return !held
}

// feedOutboxLastEnv: the Router input of the round's plan, for re-planning.
var feedOutboxLastEnv atomic.Pointer[routeEnv]

// pullFeedOutboxPass pulls one plan. It reports whether a relay stopped
// partway (held), and the relays that were held by the status book or did
// not answer, with the follows they carried.
func pullFeedOutboxPass(ctx context.Context, plan map[string][]string, rare *feedRareRound, moveRare bool, commonSince nostr.Timestamp, publish func(*nostr.Event), shortRounds map[string]int, asked map[string]bool, authorsAsked map[string]map[string]bool) (bool, map[string][]string) {
	urls := slices.Sorted(func(yield func(string) bool) {
		for u := range plan {
			if !yield(u) {
				return
			}
		}
	})
	var (
		mu     sync.Mutex
		held   bool
		failed = map[string][]string{}
		wg     sync.WaitGroup
		slots  = make(chan struct{}, feedOutboxPullWorkers)
	)
	for _, u := range urls {
		if ctx.Err() != nil {
			break
		}
		if relayHeld(u) {
			failed[u] = plan[u]
			continue
		}
		mu.Lock()
		asked[nostr.NormalizeURL(u)] = true
		asked[u] = true
		noteAsked(authorsAsked, u, plan[u])
		mu.Unlock()
		slots <- struct{}{}
		wg.Add(1)
		go func(u string, authors []string) {
			defer func() { <-slots; wg.Done() }()
			// Paged to the end, or a relay with a page of them would never
			// count as read and its mark would never move.
			rctx, cancel := context.WithTimeout(ctx, feedRarePullWait)
			rareRes := fetchPaged(rctx, []string{u}, feedRareFilter(authors, rare.since(feedRareMarkOutbox, u)), importMaxPages, publish)
			cancel()
			res := fetchPaged(ctx, []string{u}, feedCommonFilter(authors, commonSince), importMaxPages, publish)
			mu.Lock()
			defer mu.Unlock()
			if moveRare {
				rare.read(feedRareMarkOutbox, u, rareRes)
			}
			if ctx.Err() != nil {
				return
			}
			if slices.Contains(res.Silent, u) {
				delete(shortRounds, nostr.NormalizeURL(u))
				failed[u] = authors
				log.Println("📚 feed outbox: relay did not answer, skipped this round:", u)
				return
			}
			if stepShortStreaks([]string{u}, res.Short, shortRounds) {
				held = true
			}
		}(u, plan[u])
	}
	wg.Wait()
	return held, failed
}
