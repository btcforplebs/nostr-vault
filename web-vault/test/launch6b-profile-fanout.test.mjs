// Profiles (kind 0) went to every relay at once, the account's read relays and the index relays alike: the same ~170
// profiles came down three times in the signed-in first minute (LAUNCH-6, RESEARCH/NV_LAUNCH6_WEB_FIRST_MINUTE_2026_12_05.md).
// Now the index relays are asked first and the account's own relays only for whoever they had nothing for.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { PROFILE_RELAYS } from "../src/net/pool.js"

const profile = (sk, name, at = 100) => finalizeEvent({ kind: 0, created_at: at, tags: [], content: JSON.stringify({ name }) }, sk)
const vault = () => ({ feed: { async query() { return [] }, async event() { return { ok: true } } } })
let n = 0
const load = () => import(`../src/net/profiles.js?l6b=${n++}`)
const OWN = ["wss://relay.primal.net", "wss://relay.btcforplebs.com", "wss://relay.snort.social"]

/** Fake relays: url -> profiles held. -> { query, asks: [{ url, authors }] } */
function relays(byRelay) {
  const asks = []
  const query = async ([url], f) => { asks.push({ url, authors: [...f.authors] }); return (byRelay[url] ?? []).filter(e => f.authors.includes(e.pubkey)) }
  return { query, asks }
}

test("profiles the index relays hold never go to the account's own relays", async () => {
  const keys = Array.from({ length: 5 }, () => generateSecretKey()), all = keys.map((k, i) => profile(k, `p${i}`))
  const { query, asks } = relays(Object.fromEntries([...OWN, ...PROFILE_RELAYS].map(u => [u, all])))
  const m = await load()
  await m.fetchProfiles(vault(), keys.map(getPublicKey), OWN, { query })
  for (const k of keys) assert.ok(m.getProfile(getPublicKey(k)), "named")
  assert.deepEqual(asks.map(a => a.url).sort(), [...PROFILE_RELAYS].sort(), "the index relays alone")
})

test("one the index relays lack is asked of the account's own relays, alone", async () => {
  const known = generateSecretKey(), rare = generateSecretKey()
  const { query, asks } = relays({
    ...Object.fromEntries(PROFILE_RELAYS.map(u => [u, [profile(known, "known")]])),
    [OWN[1]]: [profile(known, "known"), profile(rare, "rare")],
  })
  const m = await load()
  await m.fetchProfiles(vault(), [getPublicKey(known), getPublicKey(rare)], OWN, { query })
  assert.equal(m.getProfile(getPublicKey(rare)).name, "rare")
  const second = asks.filter(a => OWN.includes(a.url))
  assert.deepEqual(second.map(a => a.url).sort(), [...OWN].sort())
  for (const a of second) assert.deepEqual(a.authors, [getPublicKey(rare)])
})

test("force still asks every relay, for the newest copy wherever it is", async () => {
  const k = generateSecretKey()
  const { query, asks } = relays({ [OWN[0]]: [profile(k, "new", 200)], ...Object.fromEntries(PROFILE_RELAYS.map(u => [u, [profile(k, "old", 100)]])) })
  const m = await load()
  await m.fetchProfiles(vault(), [getPublicKey(k)], OWN, { query, force: true })
  assert.equal(m.getProfile(getPublicKey(k)).name, "new")
  assert.equal(asks.length, OWN.length + PROFILE_RELAYS.length)
})

test("an index relay that hangs holds the account's own relays back no longer than INDEX_WAIT_MS", async () => {
  const { INDEX_WAIT_MS } = await import("../src/net/profiles.js")
  const k = generateSecretKey()
  const query = async ([url]) => (OWN.includes(url) ? [profile(k, "own")] : new Promise(() => {}))
  const m = await load()
  const t0 = Date.now()
  m.fetchProfiles(vault(), [getPublicKey(k)], OWN, { query })
  await m.namesIn([getPublicKey(k)], new Promise(() => {}))
  const took = Date.now() - t0
  assert.equal(m.getProfile(getPublicKey(k)).name, "own")
  assert.ok(took >= INDEX_WAIT_MS - 50 && took < INDEX_WAIT_MS + 1000, `named after ${took} ms`)
})
