// Profile load audit 2026-12-07 #4: the profile being opened asks every relay for its name at once, so an index relay
// that hangs (primus, purplepag.es) no longer holds the header for INDEX_WAIT_MS.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { PROFILE_RELAYS } from "../src/net/pool.js"

const profile = (sk, name, at = 100) => finalizeEvent({ kind: 0, created_at: at, tags: [], content: JSON.stringify({ name }) }, sk)
const vault = () => ({ feed: { async query() { return [] }, async event() { return { ok: true } } } })
let n = 0
const load = () => import(`../src/net/profiles.js?name1=${n++}`)
const OWN = ["wss://relay.primal.net", "wss://relay.btcforplebs.com"]

test("everyRelay: named as soon as an own relay answers, while the index relays hang", async () => {
  const k = generateSecretKey()
  const asked = []
  const query = async ([url]) => { asked.push(url); return OWN.includes(url) ? (await new Promise(r => setTimeout(r, 30)), [profile(k, "own")]) : new Promise(() => {}) }
  const m = await load()
  const t0 = Date.now()
  m.fetchProfiles(vault(), [getPublicKey(k)], OWN, { query, everyRelay: true })
  await m.namesIn([getPublicKey(k)], new Promise(() => {}))
  const took = Date.now() - t0
  assert.equal(m.getProfile(getPublicKey(k)).name, "own")
  assert.ok(took < 300, `named after ${took} ms (INDEX_WAIT_MS is ${m.INDEX_WAIT_MS})`)
  assert.deepEqual([...asked].sort(), [...OWN, ...PROFILE_RELAYS].sort(), "every relay, once each")
})

test("without everyRelay the batch path is unchanged: index relays first", async () => {
  const k = generateSecretKey()
  const asked = []
  const query = async ([url]) => { asked.push(url); return [profile(k, "x")] }
  const m = await load()
  await m.fetchProfiles(vault(), [getPublicKey(k)], OWN, { query })
  assert.deepEqual([...asked].sort(), [...PROFILE_RELAYS].sort())
})
