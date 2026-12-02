package main

import (
	"slices"

	"github.com/nbd-wtf/go-nostr"
)

// inboxTaggedKinds is every kind the inbox pulls by its #p tag: what the
// apps show or act on from events that tag you. A tag-only filter ({"#p":...}
// with no kinds) makes a relay walk its whole tag index and cost 15-17 s per
// query on relay.btcforplebs.com (84% of its DB time, 2026-12-02); the same
// filter with kinds took 1.1 s. tag_filters_need_kinds_test.go fails any
// filter that tags without kinds.
//
// Grouped by what each is for. Add a kind here when an app starts reading it
// from the inbox; anything not listed is no longer imported.
var inboxTaggedKinds = []int{
	// Notes that reply to, quote or mention you; comments; polls; articles;
	// highlights; media notes (NIP-68/71, old and new video kinds).
	nostr.KindTextNote, nostr.KindComment, 1068, 1018, nostr.KindArticle, 9802,
	20, 21, 22, 1063, 34235, 34236,
	// Reactions and reposts of your notes.
	nostr.KindReaction, nostr.KindRepost, nostr.KindGenericRepost,
	// Zaps (receipts tag the payee with p) and nutzaps.
	nostr.KindZap, 9321,
	// DMs: NIP-04 and NIP-17 gift wraps.
	nostr.KindEncryptedDirectMessage, nostr.KindGiftWrap,
	// Follow lists that add you (the Followers ledger, observeFollowList).
	nostr.KindFollowList,
	// Deletions a client tagged you on, so isDeleted can hide what they undo.
	nostr.KindDeletion,
	// Badge awards, group and live chat mentions, voice notes.
	8, 9, 42, 1311, 1222, 1244,
}

// inboxTaggedFilter is the inbox's #p pull for pTags: every inbox REQ, catch-up,
// negentropy round and backfill uses it, so they all ask for the same kinds.
func inboxTaggedFilter(pTags []string, since *nostr.Timestamp) nostr.Filter {
	return nostr.Filter{
		Kinds: slices.Clone(inboxTaggedKinds),
		Tags:  nostr.TagMap{"p": pTags},
		Since: since,
	}
}
