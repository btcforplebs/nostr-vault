// A link another app opened (NV for Linux) only ever picks a page to show. Throwaway keys only.
import test from "node:test"
import assert from "node:assert/strict"
import { naddrEncode, neventEncode, noteEncode, nprofileEncode, npubEncode, nsecEncode } from "nostr-tools/nip19"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { linkHash, openLinkRedirect } from "../src/box/open-link.js"
import { noteRefOf } from "../src/net/note-lookup.js"
import { groupAppLink } from "../src/net/group-link.js"
import { parseGroupRef } from "../src/net/group-ref.js"

const sk = generateSecretKey(), pk = getPublicKey(sk), id = "ab".repeat(32)
const open = link => openLinkRedirect(`#/open?link=${encodeURIComponent(link)}`)

test("profiles and posts open their pages", () => {
  assert.equal(open(`nostr:${npubEncode(pk)}`), `#/profile/${pk}`)
  assert.equal(open(`nostr://${npubEncode(pk)}`), `#/profile/${pk}`)
  assert.equal(open(`NOSTR:${npubEncode(pk).toUpperCase()}`), `#/profile/${pk}`)
  assert.equal(open(`nostr:${nprofileEncode({ pubkey: pk, relays: ["wss://relay.example"] })}`), `#/profile/${pk}`)
  assert.equal(open(`nostr:${noteEncode(id)}`), `#/thread/${id}`)
  assert.equal(open(`nostrvault://note/${id}`), `#/thread/${id}`)
})

test("a link's relay hints are left out: it can't pick a server for the vault to dial", () => {
  assert.equal(open(`nostr:${neventEncode({ id, author: pk, relays: ["wss://tracker.example"] })}`), `#/thread/${id}`)
  assert.deepEqual(noteRefOf(id).relays, [])
  assert.equal(noteRefOf(id).author, pk)
})

test("a group link opens the group's preview", () => {
  const ref = parseGroupRef("groups.example.com'pizza").ref
  assert.match(open(groupAppLink(ref, pk, "c0de")), /^#\/group\/[^/?]+pizza\?code=c0de$/)
  const naddr = naddrEncode({ kind: 39000, pubkey: pk, identifier: "pizza", relays: ["wss://groups.example.com"] })
  assert.match(open(`nostr:${naddr}`), /^#\/group\/[^/?]+pizza$/)
})

test("the app's own page links, with whatever they carry left behind", () => {
  assert.equal(open("nostrvault://feed"), "#/feed")
  assert.equal(open("nostrvault:///dms"), "#/messages")
  assert.equal(open("nostrvault://compose?text=hello&send=1"), "#/compose")
  assert.equal(open("nostrvault://wallet?pay=lnbc1"), "#/wallet")
})

test("anything else opens the app and nothing more", () => {
  const article = naddrEncode({ kind: 30023, pubkey: pk, identifier: "a", relays: [] })
  for (const link of ["", "nostr:", "nostr:hello", `nostr:${nsecEncode(sk)}`, `nostr:${article}`, "nostrvault://shareinbox", "nostrvault://pair?code=1",
    "nostrvault://constructor", "nostrvault://note/nope", `nostrvault://feed/${id}`, "nostrvault://group?ref=ws://127.0.0.1'x", "javascript:alert(1)", "#/compose?text=x", "https://example.com"]) {
    assert.equal(linkHash(link), null, link)
    assert.equal(open(link), "#/feed", link)
  }
  assert.equal(openLinkRedirect("#/open"), "#/feed")
  for (const h of ["", "#/feed", "#/opened?link=nostrvault://dms", "#/profile"]) assert.equal(openLinkRedirect(h), null)
})
