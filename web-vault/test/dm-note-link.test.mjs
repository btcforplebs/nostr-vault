// A note named in a DM or group chat: a "Note" link the reader taps, never a card that loads by itself.
import test from "node:test"
import assert from "node:assert/strict"
import { noteEncode, neventEncode, naddrEncode, npubEncode } from "nostr-tools/nip19"
import { dmNoteLink } from "../src/net/dm-note-link.js"

const id = "ab".repeat(32), pk = "cd".repeat(32)

test("note and nevent open the note's thread", () => {
  assert.deepEqual(dmNoteLink(noteEncode(id)), { q: { type: "note", id, relays: [] }, hash: `#/thread/${id}` })
  const ev = dmNoteLink(neventEncode({ id, author: pk, relays: ["wss://relay.example"] }))
  assert.equal(ev.hash, `#/thread/${id}`)
  assert.equal(ev.q.author, pk, "the author hint goes with it, for the lookup on the tap")
  assert.deepEqual(ev.q.relays, ["wss://relay.example"])
})

test("an addressable event is fetched on the tap, so no hash yet", () => {
  const out = dmNoteLink(naddrEncode({ kind: 30023, pubkey: pk, identifier: "post" }))
  assert.equal(out.hash, null)
  assert.deepEqual([out.q.type, out.q.kind, out.q.d], ["addr", 30023, "post"])
})

test("a group's naddr, a profile and a broken reference are not note links", () => {
  assert.equal(dmNoteLink(naddrEncode({ kind: 39000, pubkey: pk, identifier: "room", relays: ["wss://groups.example"] })), null)
  assert.equal(dmNoteLink(npubEncode(pk)), null)
  assert.equal(dmNoteLink("note1notreal"), null)
  assert.equal(dmNoteLink(""), null)
})
