package main

import "slices"

// replanFailed is the Router's second pass for one round of posts asks
// (vectors "planner.replan"): the authors every failed relay carried are
// routed again with all the failed relays left out, and an (relay, author)
// pair already asked is dropped, so a relay asked for some authors can still
// be asked for the ones it wasn't (Tron, #3516 must-fix 3). unreached are the
// carried authors with no other relay at all.
//
// asked maps a relay key (askKey) to the authors already asked there.
func replanFailed(env routeEnv, failed map[string][]string, asked map[string]map[string]bool, opt postsOptions) (again map[string][]string, unreached []string) {
	dead := map[string]bool{}
	for relay := range failed {
		dead[askKey(relay)] = true
	}
	prev := env.Unavailable
	env.Unavailable = func(k string) bool { return dead[k] || (prev != nil && prev(k)) }
	again = map[string][]string{}
	for _, relay := range slices.Sorted(mapKeys(failed)) {
		extra, un := routeReplan(env, failed[relay], relay, opt)
		unreached = append(unreached, un...)
		for k, as := range extra {
			for _, a := range as {
				if !asked[askKey(k)][a] {
					again[k] = append(again[k], a)
				}
			}
		}
	}
	for k, as := range again {
		again[k] = sortedUnique(as)
	}
	return again, sortedUnique(unreached)
}

// askKey names a relay for the asked book: its outbox key, else as given.
func askKey(relay string) string {
	if k, ok := outboxRelayKey(relay); ok {
		return k
	}
	return relay
}

// noteAsked records that authors were asked of relay.
func noteAsked(asked map[string]map[string]bool, relay string, authors []string) {
	k := askKey(relay)
	if asked[k] == nil {
		asked[k] = map[string]bool{}
	}
	for _, a := range authors {
		asked[k][a] = true
	}
}
