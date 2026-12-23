// Profile load audit 2026-12-07 #6: a profile's hidden tabs ask after its first notes are drawn, and never of the
// user's own read relays (inboxes, which rate-limited them).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { notesGate, theirReadRelays, theirWriteRelays, EXTRAS_WAIT_MS } from "../src/net/person-extras.js"
import { DEFAULT_RELAYS } from "../src/net/pool.js"

test("the gate opens on go(), or after the wait, once", async () => {
  let fire
  const g = notesGate(EXTRAS_WAIT_MS, f => { fire = f })
  let opened = 0
  g.p.then(() => opened++)
  await new Promise(r => setTimeout(r, 5))
  assert.equal(opened, 0)
  g.go(); fire()
  await new Promise(r => setTimeout(r, 5))
  assert.equal(opened, 1)
  const late = notesGate(10)
  await late.p // the backstop alone opens it
})

test("their relays plus the defaults; nothing of the user's own", () => {
  const lists = { relays: { read: ["wss://their-read.example"], write: ["wss://their-write.example"] } }
  assert.deepEqual(theirWriteRelays(lists), ["wss://their-write.example", ...DEFAULT_RELAYS])
  assert.deepEqual(theirReadRelays(lists), ["wss://their-read.example", ...DEFAULT_RELAYS])
  assert.deepEqual(theirWriteRelays(undefined), DEFAULT_RELAYS)
})

test("PersonScreen: extras, Tagged and the live watch wait on the gate; no account read relays in their asks", () => {
  const src = readFileSync(new URL("../src/screens/PersonScreen.jsx", import.meta.url), "utf8")
  assert.equal((src.match(/Promise\.all\(\[listsP, afterNotes\.p\]\)/g) ?? []).length, 2, "extras and the live watch")
  assert.match(src, /await afterNotes\.p, pageState\(tags, await openTagged/)
  assert.match(src, /notes\.items\.length \|\| !notes\.opening\) afterNotes\.go\(\)/)
  assert.match(src, /fetchPersonLists\(pubkey, \[\]\)/)
  assert.doesNotMatch(src, /personMusic\([^)]*account\.relays/)
})
