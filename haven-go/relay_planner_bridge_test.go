package main

import (
	"context"
	"sync"

	"github.com/nbd-wtf/go-nostr"
)

// In tests the engine's Planner sends each REQ through importPage, one
// filter at a time, so the fake relays the feed sync tests install there
// (withPagingRelays and friends) answer the Planner too. A test that wants
// its own exec swaps relayPlan (withFakePlanner).
func init() {
	relayPlan.exec = execViaImportPage
	// No NIP-11 fetches to the fake relays' made-up hosts.
	warmRelayInfo = func(string) {}
}

func execViaImportPage(ctx context.Context, relay string, filters nostr.Filters) relayAnswer {
	var (
		mu  sync.Mutex
		wg  sync.WaitGroup
		out = relayAnswer{EOSE: true}
	)
	for _, f := range filters {
		wg.Add(1)
		go func(f nostr.Filter) {
			defer wg.Done()
			evs, eose := importPage(ctx, relay, f)
			mu.Lock()
			defer mu.Unlock()
			out.Events = append(out.Events, evs...)
			out.EOSE = out.EOSE && eose
		}(f)
	}
	wg.Wait()
	return out
}
