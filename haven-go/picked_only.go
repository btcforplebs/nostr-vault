package main

import (
	"slices"

	"github.com/nbd-wtf/go-nostr"
)

// Posts meant for chosen relays only (Logen, 2026-12-30: "groups posts are
// group only"). The apps' Groups and Relays feeds send a post to the picked
// relays and nowhere else, but the vault finds it there on its next catch-up
// (or is one of the picked relays), and the two-way sync then uploaded it to
// the owner's other relays.
//
// The apps mark such a post with this tag before signing it, so every one of
// the owner's vaults knows it by the note alone: one that pulls it from a
// picked relay before hearing from the phone, one on another device, and any
// of them after a restart, a restore or a copy between devices. The tag names
// no relays. Apps: PickedOnlyMark.swift, PickedOnlyMark.kt.
var pickedOnlyTag = nostr.Tag{"nostr-vault", "picked-relays-only"}

// isPickedOnly reports whether ev carries the apps' mark.
func isPickedOnly(ev *nostr.Event) bool {
	return slices.ContainsFunc(ev.Tags, func(t nostr.Tag) bool {
		return len(t) >= 2 && t[0] == pickedOnlyTag[0] && t[1] == pickedOnlyTag[1]
	})
}

// isGroupMessage reports whether ev belongs to a group (NIP-29: messages,
// reactions, joins and admin actions carry the group's id in an "h" tag,
// whichever app wrote them). Only the group's own relay should have it.
func isGroupMessage(ev *nostr.Event) bool {
	return slices.ContainsFunc(ev.Tags, func(t nostr.Tag) bool {
		return len(t) >= 2 && t[0] == "h"
	})
}

// staysWhereSent reports whether the vault keeps ev to itself: stored and
// served like any note, never uploaded by the sync, blasted, sent for a paired
// phone or sent from the queue. The tag doesn't say which relay a group is on,
// so the vault can't send a group message to its own group either; the apps
// send those straight to the group's relay.
func staysWhereSent(ev *nostr.Event) bool {
	return isPickedOnly(ev) || isGroupMessage(ev)
}
