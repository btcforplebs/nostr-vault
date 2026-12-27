package main

import (
	"context"
	"slices"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
)

// A kind 4 from someone you don't follow is kept once you have written to
// them: they are in a conversation with you, not a stranger. Anyone else's
// still waits in the apps' Requests.
//
// "Written to" is read from what the vault holds: a kind 4 the account signed
// (the outbox gets those from every device, live and in catch-up), or a gift
// wrap to them alone, the copy of a NIP-17 message the app leaves on the
// chat relay as it sends. A NIP-17 message sent from another device leaves
// nothing the vault can read: its wrap goes to the other person only. And a
// wrap doesn't say who sent it, so on a vault with several accounts one
// account's NIP-17 message counts for all of them.

// lastWrittenTo is the date of the newest message account sent to pubkey,
// and whether there is one.
func lastWrittenTo(ctx context.Context, account, pubkey string) (nostr.Timestamp, bool) {
	qctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	to := nostr.TagMap{"p": []string{pubkey}}
	mine := func(ev *nostr.Event) bool { return ev.PubKey == account }
	at, ok := newestMatch(qctx, outboxDB, nostr.Filter{Kinds: []int{nostr.KindEncryptedDirectMessage}, Authors: []string{account}, Tags: to}, mine)
	if !ok {
		// To them alone. Wraps addressed to you come from anyone, so one that
		// also names a stranger would let that stranger in. Those can also
		// come in any number, so the look goes on past them.
		at, ok = newestMatch(qctx, chatDB, nostr.Filter{Kinds: []int{nostr.KindGiftWrap}, Tags: to}, func(ev *nostr.Event) bool {
			return len(taggedAccounts(ev)) == 0
		})
	}
	return at, ok
}

// newestMatch pages back through f, newest first, to the first event want
// accepts.
func newestMatch(ctx context.Context, db DBBackend, f nostr.Filter, want func(*nostr.Event) bool) (at nostr.Timestamp, found bool) {
	const page = 500
	if db == nil {
		return 0, false
	}
	f.Limit = page
	for ctx.Err() == nil {
		ch, err := db.QueryEvents(ctx, f)
		if err != nil || ch == nil {
			return 0, false
		}
		n, oldest := 0, nostr.Timestamp(0)
		for ev := range ch { // to the end: the store holds a transaction open
			n++
			if oldest == 0 || ev.CreatedAt < oldest {
				oldest = ev.CreatedAt
			}
			if want(ev) {
				at, found = max(at, ev.CreatedAt), true
			}
		}
		if found || n < page {
			return at, found
		}
		// The page's oldest second again, for what it cut off there, unless
		// that second filled the whole page.
		if f.Until != nil && *f.Until == oldest {
			oldest--
		}
		f.Until = &oldest
	}
	return 0, false
}

// answersDMFrom reports whether ev is a kind 4 DM from someone account has
// written to.
func answersDMFrom(ctx context.Context, account, pubkey string, ev *nostr.Event) bool {
	if ev.Kind != nostr.KindEncryptedDirectMessage {
		return false
	}
	_, ok := lastWrittenTo(ctx, account, pubkey)
	return ok
}

// rejectRecheck is one round's second look at remembered refusals: whether the
// author may now reach an account the event tagged, or, for a kind 4, that
// account has written to them since. The same rules as classifyInboxEvent, or a
// refused event would be downloaded again every round.
func rejectRecheck(ctx context.Context) func(rejectEntry) bool {
	written := map[[2]string]bool{} // one person can have many refused messages
	return func(e rejectEntry) bool {
		if mayNowReach(ctx, e.pubkey, e.accounts) {
			return true
		}
		// Kind 0 is a refusal saved before kinds were: it gets one more look.
		if e.kind != nostr.KindEncryptedDirectMessage && e.kind != 0 {
			return false
		}
		return slices.ContainsFunc(e.accounts, func(account string) bool {
			key := [2]string{account, e.pubkey}
			ok, seen := written[key]
			if !seen {
				if !blockedBy(account, e.pubkey) {
					_, ok = lastWrittenTo(ctx, account, e.pubkey)
				}
				written[key] = ok
			}
			return ok
		})
	}
}

// alreadyAnswered reports whether ev is a kind 4 let in only because you wrote
// to its author, dated before what you wrote: you have seen it, so storing it
// now is not news.
func alreadyAnswered(ctx context.Context, ev *nostr.Event, recipients []string) bool {
	if ev.Kind != nostr.KindEncryptedDirectMessage {
		return false
	}
	return !slices.ContainsFunc(recipients, func(account string) bool {
		if inAccountsWeb(ctx, account, ev.PubKey) {
			return true
		}
		at, ok := lastWrittenTo(ctx, account, ev.PubKey)
		return !ok || ev.CreatedAt > at
	})
}

// strangerDMsMax bounds the refused kind 4s kept in memory; the oldest go first.
const strangerDMsMax = 200

// strangerDMs holds the kind 4s the live DM subscription refused because
// their author is a stranger, and gives them another look when a message you
// wrote to that person arrives. A relay sends stored events newest first, so
// their answer to you comes before your own message.
type strangerDMs struct{ held []nostr.RelayEvent }

// take passes ev on to process, or holds it. Not safe for concurrent use.
func (s *strangerDMs) take(ctx context.Context, ev nostr.RelayEvent, process func(nostr.RelayEvent)) {
	if ev.Kind != nostr.KindEncryptedDirectMessage {
		process(ev)
		return
	}
	if isOwnKey(ev.PubKey) {
		if outboxDB != nil {
			processOwnerEvent(ctx, ev, eventstore.RelayWrapper{Store: outboxDB})
		}
		process(ev) // one of your accounts may have written to another
		s.release(func(old nostr.RelayEvent) bool { return ev.Tags.ContainsAny("p", []string{old.PubKey}) }, process)
		return
	}
	if classifyInboxEvent(ctx, ev.Event).reason == rejectNotInWot {
		if len(s.held) >= strangerDMsMax {
			s.held = slices.Delete(s.held, 0, 1)
		}
		s.held = append(s.held, ev)
		return
	}
	process(ev)
}

// release passes on the held messages that match, oldest first.
func (s *strangerDMs) release(match func(nostr.RelayEvent) bool, process func(nostr.RelayEvent)) {
	var out []nostr.RelayEvent
	s.held = slices.DeleteFunc(s.held, func(ev nostr.RelayEvent) bool {
		if match(ev) {
			out = append(out, ev)
			return true
		}
		return false
	})
	slices.SortStableFunc(out, func(a, b nostr.RelayEvent) int { return int(a.CreatedAt - b.CreatedAt) })
	for _, ev := range out {
		process(ev)
	}
}
