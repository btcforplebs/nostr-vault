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
// nothing the vault can read: its wrap goes to the other person only.

// lastWrittenTo is the date of the newest message account sent to pubkey,
// and whether there is one.
func lastWrittenTo(ctx context.Context, account, pubkey string) (nostr.Timestamp, bool) {
	qctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	var newest nostr.Timestamp
	found := false
	look := func(db DBBackend, f nostr.Filter, mine func(*nostr.Event) bool) {
		if db == nil {
			return
		}
		ch, err := db.QueryEvents(qctx, f)
		if err != nil || ch == nil {
			return
		}
		for ev := range ch { // to the end: the store holds a transaction open
			if mine(ev) {
				newest, found = max(newest, ev.CreatedAt), true
			}
		}
	}
	to := nostr.TagMap{"p": []string{pubkey}}
	look(outboxDB, nostr.Filter{Kinds: []int{nostr.KindEncryptedDirectMessage}, Authors: []string{account}, Tags: to, Limit: 1},
		func(ev *nostr.Event) bool { return ev.PubKey == account })
	if !found {
		// To them alone. Wraps addressed to you come from anyone, so one that
		// also names a stranger would let that stranger in.
		look(chatDB, nostr.Filter{Kinds: []int{nostr.KindGiftWrap}, Tags: to, Limit: 20}, func(ev *nostr.Event) bool {
			return len(taggedAccounts(ev)) == 0
		})
	}
	return newest, found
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
