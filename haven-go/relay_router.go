package main

import (
	"slices"
	"sort"
)

// Router (relay loading plan, lane E3;
// RESEARCH/NV_RELAY_LOADING_HOLISTIC_PLAN_2026_12_11.md §1): one answer to
// "which relays for this intent", NIP-65 as Gossip, Coracle and Amethyst do
// it. The rules are docs/relay-loading/vectors.json "router" and
// "planner.replan"; these functions are pure, and routeLive (relay_loads.go)
// feeds them the directory's lists and the status book's holds.
//
// Every relay in an answer is a normalised key (outboxRelayKey), ordered,
// with no duplicates. "Usable" means: normalises, isn't dead, isn't
// unavailable (refused, rate-limited, in backoff, or CLOSED this pass), and
// for notes isn't index-only.

// Router constants (vectors "constants").
const (
	routerPostsCoverage        = 2
	routerPostsMaxExtra        = 20
	routerRepliesAuthorRead    = 3
	routerNoteAuthorWrite      = 3
	routerPublishReadPerTagged = 2
)

// routerDead are relays gone for good: never dialled.
var routerDead = map[string]bool{
	"wss://nos.lol": true, "wss://nostr.mom": true, "wss://offchain.pub": true,
}

// routerIndexOnly keep profiles and relay lists, not notes.
var routerIndexOnly = map[string]bool{
	"wss://purplepag.es": true, "wss://user.kindpag.es": true, "wss://profiles.nostrver.se": true,
	"wss://indexer.coracle.social": true, "wss://directory.yabu.me": true,
}

// routeEnv is what every route reads besides its intent.
type routeEnv struct {
	OwnRead  []string
	OwnWrite []string
	OwnDM    []string
	Lists    map[string]RelayLists // by pubkey; a missing entry = no list known
	// Unavailable: a normalised key that may not be used now. nil = none.
	Unavailable func(key string) bool
}

// usable normalises raw and reports whether it may be asked.
func (e routeEnv) usable(raw string, forNotes bool) (string, bool) {
	k, ok := outboxRelayKey(raw)
	if !ok || routerDead[k] || (forNotes && routerIndexOnly[k]) {
		return "", false
	}
	if e.Unavailable != nil && e.Unavailable(k) {
		return "", false
	}
	return k, true
}

// appendUsable adds each usable relay of raws to out once, in order.
func (e routeEnv) appendUsable(out []string, raws []string, forNotes bool) []string {
	for _, r := range raws {
		if k, ok := e.usable(r, forNotes); ok && !slices.Contains(out, k) {
			out = append(out, k)
		}
	}
	return out
}

// ── posts: Following, a profile, By person ──────────────────────────────

type postsOptions struct {
	Coverage int // 0 = routerPostsCoverage
	MaxExtra int // 0 = routerPostsMaxExtra
	// Public fallback: opt-in only. Each no-list author goes to every
	// usable fallback relay.
	FallbackOn bool
	Fallback   []string
}

// postsPlan is the posts route's answer.
type postsPlan struct {
	Extra    map[string][]string // relay → sorted authors asked there
	OwnOnly  []string            // has a list, needs nothing extra
	NoList   []string            // no 10002
	Fallback map[string][]string // relay → sorted no-list authors (only when on)
}

// routePosts asks each author on `coverage` of their usable write relays, a
// relay already in own_read counting as one, picking extra relays greedily
// (most still-needed authors first, ties to the smaller key), at most
// maxExtra of them.
func routePosts(env routeEnv, authors []string, opt postsOptions) postsPlan {
	coverage, maxExtra := opt.Coverage, opt.MaxExtra
	if coverage <= 0 {
		coverage = routerPostsCoverage
	}
	if maxExtra <= 0 {
		maxExtra = routerPostsMaxExtra
	}
	own := map[string]bool{}
	for _, r := range env.OwnRead {
		if k, ok := env.usable(r, true); ok {
			own[k] = true
		}
	}
	plan := postsPlan{Extra: map[string][]string{}, OwnOnly: []string{}, NoList: []string{}, Fallback: map[string][]string{}}
	candidates := map[string]map[string]bool{} // relay → authors it would reach
	need := map[string]int{}
	for _, a := range sortedUnique(authors) {
		l, ok := env.Lists[a]
		if !ok || l.Write == nil {
			plan.NoList = append(plan.NoList, a)
			continue
		}
		usable := env.appendUsable(nil, l.Write, true)
		n := min(coverage, len(usable))
		for _, k := range usable {
			if own[k] {
				n--
			}
		}
		if n <= 0 {
			plan.OwnOnly = append(plan.OwnOnly, a)
			continue
		}
		need[a] = n
		for _, k := range usable {
			if own[k] {
				continue
			}
			if candidates[k] == nil {
				candidates[k] = map[string]bool{}
			}
			candidates[k][a] = true
		}
	}
	for len(plan.Extra) < maxExtra {
		best, bestGain := "", 0
		for k, as := range candidates {
			gain := 0
			for a := range as {
				if need[a] > 0 {
					gain++
				}
			}
			if gain == 0 {
				continue
			}
			if best == "" || gain > bestGain || (gain == bestGain && k < best) {
				best, bestGain = k, gain
			}
		}
		if best == "" {
			break
		}
		var picked []string
		for a := range candidates[best] {
			if need[a] > 0 {
				need[a]--
				picked = append(picked, a)
			}
		}
		delete(candidates, best)
		sort.Strings(picked)
		plan.Extra[best] = picked
	}
	if opt.FallbackOn && len(plan.NoList) > 0 {
		for _, k := range env.appendUsable(nil, opt.Fallback, true) {
			plan.Fallback[k] = slices.Clone(plan.NoList)
		}
	}
	return plan
}

// routeReplan is the posts route again for the authors a relay carried,
// after it CLOSED, refused or rate-limited us: that relay (now unavailable)
// is left out. Authors with no other way to be read (no extra relay picked,
// none of their relays one of the owner's) are unreached for this pass.
func routeReplan(env routeEnv, carried []string, failed string, opt postsOptions) (extra map[string][]string, unreached []string) {
	failedKey, _ := outboxRelayKey(failed)
	prev := env.Unavailable
	env.Unavailable = func(k string) bool { return k == failedKey || (prev != nil && prev(k)) }
	plan := routePosts(env, carried, opt)
	reached := map[string]bool{}
	for _, as := range plan.Extra {
		for _, a := range as {
			reached[a] = true
		}
	}
	own := env.appendUsable(nil, env.OwnRead, true)
	for _, a := range sortedUnique(carried) {
		if reached[a] {
			continue
		}
		onOwn := false
		if l, ok := env.Lists[a]; ok {
			for _, r := range l.Write {
				if k, ok := env.usable(r, true); ok && slices.Contains(own, k) {
					onOwn = true
					break
				}
			}
		}
		if !onOwn {
			unreached = append(unreached, a)
		}
	}
	return plan.Extra, unreached
}

// ── one note: replies, a missing note ───────────────────────────────────

// routeReplies: replies and reactions to a note: your read relays, then the
// note's e hint, then the first routerRepliesAuthorRead usable read relays
// of its author that aren't already in the set.
func routeReplies(env routeEnv, author, hint string) []string {
	out := env.appendUsable([]string{}, env.OwnRead, false)
	if hint != "" {
		out = env.appendUsable(out, []string{hint}, true)
	}
	if l, ok := env.Lists[author]; ok {
		added := 0
		for _, r := range l.Read {
			if added >= routerRepliesAuthorRead {
				break
			}
			if k, ok := env.usable(r, true); ok && !slices.Contains(out, k) {
				out = append(out, k)
				added++
			}
		}
	}
	return out
}

// routeNote: tiers for a note missing here, asked one after another: the
// hint, then up to routerNoteAuthorWrite of its author's usable write relays
// not in an earlier tier, then the indexers. Empty tiers are left out.
func routeNote(env routeEnv, author, hint string) [][]string {
	var tiers [][]string
	var seen []string
	if hint != "" {
		if t := env.appendUsable(nil, []string{hint}, true); len(t) > 0 {
			tiers = append(tiers, t)
			seen = append(seen, t...)
		}
	}
	if l, ok := env.Lists[author]; ok && author != "" {
		var t []string
		for _, r := range l.Write {
			if len(t) >= routerNoteAuthorWrite {
				break
			}
			if k, ok := env.usable(r, true); ok && !slices.Contains(seen, k) && !slices.Contains(t, k) {
				t = append(t, k)
			}
		}
		if len(t) > 0 {
			tiers = append(tiers, t)
			seen = append(seen, t...)
		}
	}
	var idx []string
	for _, r := range directoryIndexers {
		if k, ok := env.usable(r, false); ok && !slices.Contains(seen, k) && !slices.Contains(idx, k) {
			idx = append(idx, k)
		}
	}
	if len(idx) > 0 {
		tiers = append(tiers, idx)
	}
	return tiers
}

// ── you: mentions, DMs, publishing ──────────────────────────────────────

// routeMentions: your mentions come from your read relays.
func routeMentions(env routeEnv) []string {
	return env.appendUsable([]string{}, env.OwnRead, false)
}

// errNoDMRelays: the recipient has no 10050. Nothing is sent; there is no
// fallback to their read relays or public ones (lean §0, decision 6).
const errNoDMRelays = "no_dm_relays"

// routeDMSend: the recipient's 10050 only.
func routeDMSend(env routeEnv, recipient string) (relays []string, errCode string) {
	l, ok := env.Lists[recipient]
	if !ok || l.DM == nil {
		return []string{}, errNoDMRelays
	}
	out := env.appendUsable([]string{}, l.DM, false)
	if len(out) == 0 {
		return out, errNoDMRelays
	}
	return out, ""
}

// routeDMRead: your 10050, read with NIP-42.
func routeDMRead(env routeEnv) (relays []string, auth bool) {
	return env.appendUsable([]string{}, env.OwnDM, false), true
}

// routePublish: your write relays, plus routerPublishReadPerTagged usable
// read relays of each tagged person (one already in the set counts as one
// of their two). A tagged person with no list adds nothing.
func routePublish(env routeEnv, tagged []string) []string {
	out := env.appendUsable([]string{}, env.OwnWrite, false)
	for _, p := range tagged {
		l, ok := env.Lists[p]
		if !ok {
			continue
		}
		n := 0
		for _, r := range l.Read {
			if n >= routerPublishReadPerTagged {
				break
			}
			k, ok := env.usable(r, true)
			if !ok {
				continue
			}
			if !slices.Contains(out, k) {
				out = append(out, k)
			}
			n++
		}
	}
	return out
}

func sortedUnique(xs []string) []string {
	out := slices.Clone(xs)
	slices.Sort(out)
	return slices.Compact(out)
}
