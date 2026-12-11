package main

import (
	"context"
	"slices"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
)

// The relay directory on the Vault's routes (relay_directory.go, lane E1).
//
// The directory is served on /feed, not /lists: /lists is the owner's list
// history (list_history_relay.go), which already answers 10002 and 10050 for
// the vault's own accounts with every kept version. On /feed:
//
//   - a write of a 10002 or 10050 is taken (OnlyFeedKinds) and filed, so the
//     apps and the web vault can hand in lists they fetched themselves;
//   - a read for those kinds gets the stored lists, and a read from a client
//     that passed the /feed read rules queues the missing and stale ones for
//     the engine to fetch; they reach the open REQ live when they arrive;
//   - a stored read that does not name those kinds never sees them, so the
//     feed screens' kind-less reads get notes only, as before. Live delivery
//     is not filtered: an open REQ with no kinds (authors only) also gets
//     10002/10050 as they arrive (khatru's listener checks filter.Matches
//     only, third_party/khatru/listener.go). Clients reading /feed live should
//     name their kinds (Tron, PR 3512).
//
// This also closes the web /feed 10002 gap (web-vault followOutboxes and
// relayListsFor read 10002 from /feed first, which until now took no lists).

// wireRelayDirectory adds the directory's hooks to /feed and the outbox. It
// runs after each route's own read rules and queries are set.
func wireRelayDirectory(feed, outbox *khatru.Relay) {
	if feed != nil {
		// Last, so it runs only for a read every other rule allowed.
		feed.RejectFilter = append(feed.RejectFilter, directoryReadAsk)
		for i, q := range feed.QueryEvents {
			feed.QueryEvents[i] = directoryKindsOnlyWhenAsked(q)
		}
		feed.OnEventSaved = append(feed.OnEventSaved, directoryNoteSaved)
	}
	if outbox != nil {
		// The vault's accounts publishing a new list.
		outbox.OnEventSaved = append(outbox.OnEventSaved, directoryNoteSaved)
	}
}

func directoryNoteSaved(_ context.Context, ev *nostr.Event) {
	if ev != nil && isDirectoryKind(ev.Kind) {
		relayDir.noteStored(ev)
	}
}

// filterNamesDirectoryKinds: the filter asks for 10002 or 10050 by kind.
func filterNamesDirectoryKinds(f nostr.Filter) bool {
	return slices.ContainsFunc(f.Kinds, isDirectoryKind)
}

// directoryReadAsk never refuses: a read for lists by author marks those
// pubkeys used and asks the engine for the ones missing or stale.
func directoryReadAsk(_ context.Context, f nostr.Filter) (bool, string) {
	if filterNamesDirectoryKinds(f) && len(f.Authors) > 0 {
		authors := f.Authors
		if len(authors) > dirBatchMax*4 {
			authors = authors[:dirBatchMax*4]
		}
		relayDir.Peek(authors)
	}
	return false, ""
}

// directoryKindsOnlyWhenAsked passes q's events on, minus relay lists when
// the filter did not ask for them by kind.
func directoryKindsOnlyWhenAsked(q func(context.Context, nostr.Filter) (chan *nostr.Event, error)) func(context.Context, nostr.Filter) (chan *nostr.Event, error) {
	return func(ctx context.Context, f nostr.Filter) (chan *nostr.Event, error) {
		ch, err := q(ctx, f)
		if err != nil || ch == nil || filterNamesDirectoryKinds(f) || (len(f.Kinds) > 0) {
			// A filter with kinds that leaves the list kinds out gets none
			// from the store anyway.
			return ch, err
		}
		out := make(chan *nostr.Event)
		go func() {
			defer close(out)
			for ev := range ch {
				if ev != nil && isDirectoryKind(ev.Kind) {
					continue
				}
				select {
				case out <- ev:
				case <-ctx.Done():
					// Drain so the store's sender can finish.
					for range ch {
					}
					return
				}
			}
		}()
		return out, nil
	}
}
