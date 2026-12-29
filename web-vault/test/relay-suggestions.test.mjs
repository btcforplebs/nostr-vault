// Settings › Relays › Recommended: follows' write relays ranked by how many follows use each, and the fastest
// well-known relays (iPhone RelayMatrix.followSuggestions / fastest, RelayMatrixTests). No network.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { followSuggestions, followsWithRelayLists, fastest, outboxFrom, writeRelaysOf, followOutboxes, WELL_KNOWN_RELAYS } from "../src/net/relay-suggestions.js"

const outbox = obj => new Map(Object.entries(obj))

test("follows' write relays rank by how many follows use each, ties by address", () => {
  const got = followSuggestions({
    follows: ["a", "b", "c", "d"],
    outbox: outbox({
      a: ["wss://nos.lol", "wss://relay.zeta.com", "wss://relay.alpha.com"],
      b: ["wss://nos.lol/", "wss://relay.zeta.com", "wss://relay.alpha.com"],
      c: ["wss://NOS.lol", "wss://relay.alpha.com"],
      d: ["wss://nos.lol"],
    }),
  })
  assert.deepEqual(got, [
    // nos.lol is dead (pool.js DEAD_RELAY_HOSTS): never suggested, however many follows list it.
    { url: "wss://relay.alpha.com", follows: 3 },
    { url: "wss://relay.zeta.com", follows: 2 },
  ])
})

test("a follow counts once per relay, and a relay needs two follows", () => {
  const got = followSuggestions({ follows: ["a", "a", "b"], outbox: outbox({ a: ["wss://x.com", "wss://x.com/", "wss://only.com"], b: ["wss://x.com"] }) })
  assert.deepEqual(got, [{ url: "wss://x.com", follows: 2 }])
})

test("yours, Never Connect and relays nobody else can reach are left out; capped at the limit", () => {
  const many = Array.from({ length: 12 }, (_, i) => `wss://r${String(i).padStart(2, "0")}.com`)
  const lists = [...many, "wss://yours.com", "wss://blocked.com", "ws://plain.com", "wss://localhost", "wss://x.onion", "wss://192.168.1.2", "wss://172.20.0.1"]
  const got = followSuggestions({ follows: ["a", "b"], outbox: outbox({ a: lists, b: lists }), taken: ["wss://YOURS.com/"], blocked: u => u === "wss://blocked.com" })
  assert.equal(got.length, 8)
  assert.deepEqual(got.map(s => s.url), many.slice(0, 8))
})

test("followsWithRelayLists counts follows with a known write list", () => {
  assert.equal(followsWithRelayLists(["a", "b", "c", "a"], outbox({ a: ["wss://x.com"], b: [] })), 1)
})

test("fastest: answered only, quickest first, yours and blocked skipped, five at most", () => {
  const ms = { "wss://relay.primal.net": 90, "wss://relay.snort.social": 90, "wss://relay.nostrcheck.me": 40,
    "wss://nostr.oxtr.dev": 500, "wss://relay.nostr.net": 120, "wss://nostr.bitcoiner.social": 700 }
  assert.deepEqual(fastest(WELL_KNOWN_RELAYS, ms, { taken: ["wss://relay.nostrcheck.me"], blocked: u => u === "wss://relay.nostr.net" }),
    ["wss://relay.primal.net", "wss://relay.snort.social", "wss://nostr.oxtr.dev", "wss://nostr.bitcoiner.social"])
})

test("the newest 10002 per follow wins; read-only relays aren't write relays", () => {
  const ev = (pubkey, created_at, tags) => ({ kind: 10002, pubkey, created_at, tags })
  const got = outboxFrom([
    ev("a", 1, [["r", "wss://old.com"]]),
    ev("a", 2, [["r", "wss://new.com"], ["r", "wss://in.com", "read"], ["r", "wss://out.com", "write"]]),
    ev("z", 3, [["r", "wss://stranger.com"]]),
  ], ["a"])
  assert.deepEqual([...got], [["a", ["wss://new.com", "wss://out.com"]]])
  assert.deepEqual(writeRelaysOf(undefined), [])
})

test("followOutboxes reads Haven first and asks the network only for the rest", async () => {
  const asked = []
  const vault = { feed: { query: async f => f.authors.includes("a") ? [{ kind: 10002, pubkey: "a", created_at: 1, tags: [["r", "wss://h.com"]] }] : [] } }
  const query = async (relays, f) => { asked.push(f.authors); return [{ kind: 10002, pubkey: "b", created_at: 1, tags: [["r", "wss://n.com"]] }] }
  const got = await followOutboxes({ vault, follows: ["a", "b"], relays: ["wss://read.com"], query })
  assert.deepEqual(asked, [["b"]])
  assert.deepEqual(Object.fromEntries(got), { a: ["wss://h.com"], b: ["wss://n.com"] })
})

// Relays that answer when told to: `answers` is [ms, events] per relay; null never ends. As LivePool.querySync: `first`
// hears each event, and the read resolves once every relay is done.
const paced = answers => (relays, f, { first }) => new Promise(resolve => {
  const all = []
  let left = answers.length
  for (const [ms, evs, ends = true] of answers) setTimeout(() => { for (const e of evs) { all.push(e); first?.(e) } if (ends && --left === 0) resolve(all) }, ms)
})
const list = (pubkey, created_at, url) => ({ kind: 10002, pubkey, created_at, tags: [["r", url]] })
const SILENT = [0, [], false]

test("followOutboxes: once every author has a list, a silent relay gets the grace and no more (bad relays, item 5)", { timeout: 5000 }, async () => {
  const t0 = Date.now(), heard = new Set()
  const got = await followOutboxes({ follows: ["a", "b"], relays: [], heard, graceMs: 60, query: paced([[5, [list("a", 1, "wss://a1.com")]], [20, [list("b", 1, "wss://b1.com")]], SILENT]) })
  assert.deepEqual(Object.fromEntries(got), { a: ["wss://a1.com"], b: ["wss://b1.com"] })
  assert.deepEqual([...heard].sort(), ["a", "b"])
  assert.ok(Date.now() - t0 >= 60 && Date.now() - t0 < 2000, `${Date.now() - t0} ms`)
})

test("followOutboxes: a newer list inside the grace wins", { timeout: 5000 }, async () => {
  const got = await followOutboxes({ follows: ["a"], relays: [], graceMs: 200, query: paced([[5, [list("a", 1, "wss://old.com")]], [30, [list("a", 2, "wss://new.com")]], SILENT]) })
  assert.deepEqual(got.get("a"), ["wss://new.com"])
})

test("followOutboxes: an author with no list yet keeps the ask open for every relay, and other people's lists don't count", async () => {
  const slow = [150, [list("b", 1, "wss://late.com")]]
  const got = await followOutboxes({ follows: ["a", "b"], relays: [], graceMs: 10, query: paced([[5, [list("a", 1, "wss://a1.com"), list("z", 1, "wss://z.com"), { kind: 1, pubkey: "b", created_at: 1, tags: [] }]], slow]) })
  assert.deepEqual(got.get("b"), ["wss://late.com"], "the slow relay's list is used")
})

test("followOutboxes: relays that all answer end the ask at once, with no grace added", async () => {
  const t0 = Date.now()
  await followOutboxes({ follows: ["a"], relays: [], graceMs: 5000, query: paced([[5, [list("a", 1, "wss://a1.com")]], [10, []]]) })
  assert.ok(Date.now() - t0 < 1000, `${Date.now() - t0} ms`)
})

test("the well-known list matches the iPhone's; Recommended says the one-page plan's words", () => {
  const swift = readFileSync(new URL("../../HavenApp/HavenApp/Models/RelayMatrix.swift", import.meta.url), "utf8")
  for (const url of WELL_KNOWN_RELAYS) assert.ok(swift.includes(`"${url}"`), url)
  // The apps move to these words next (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md §7).
  const words = readFileSync(new URL("../src/screens/settings/relays-draft.js", import.meta.url), "utf8")
  for (const w of ["Picked for you: open to everyone, fast from here, or where people you follow post.", "Works for posts, reading and messages",
    "you follow post here", "Fast from here · "]) assert.ok(words.includes(w), w)
})
