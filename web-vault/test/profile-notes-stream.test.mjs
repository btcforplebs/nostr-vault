// Profile load audit 2026-12-07 #2: a profile's opening notes draw as each relay's land, not once the slowest relay
// (or its timeout) has answered.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { openPersonNotes, syncPersonNotes, readPersonNotes, throttled } from "../src/net/person.js"

const sleep = ms => new Promise(r => setTimeout(r, ms))
const vault = () => ({ feed: { async query() { return [] } } })

test("throttled: first call at once, bursts folded, the last never dropped", async () => {
  let n = 0
  const f = throttled(() => n++, 50)
  f(); f(); f()
  await sleep(10); assert.equal(n, 1)
  f(); f()
  await sleep(80); assert.equal(n, 2)
})

test("opening notes show while a slow relay still holds the ask", async () => {
  const them = generateSecretKey(), pk = getPublicKey(them)
  const note = finalizeEvent({ kind: 1, created_at: 100, tags: [], content: "fast relay" }, them)
  const lists = { relays: { read: [], write: [] }, contacts: undefined, found: false }
  // The default relays: one answers at 20 ms, another never sends EOSE until 1 s.
  const query = async (relays, filter, o) => { await sleep(20); o.onevent?.(note); await sleep(1000); return [note] }
  const sync = (v, p, relays, o = {}) => syncPersonNotes(v, p, relays, { ...o, query })
  const shown = []
  const t0 = Date.now()
  const done = openPersonNotes(vault(), pk, Promise.resolve(lists), { sync, read: readPersonNotes, drawMs: 50, show: evs => shown.push([Date.now() - t0, evs.length]) })
  await sleep(200)
  assert.ok(shown.length >= 1, "drawn before the slow relay ended")
  assert.ok(shown[0][0] < 150, `first draw at ${shown[0][0]} ms`)
  assert.equal(shown[0][1], 1)
  const got = await done
  assert.deepEqual(got.map(e => e.id), [note.id])
})
