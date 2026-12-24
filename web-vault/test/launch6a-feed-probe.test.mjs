// The follows' feed asked every read relay for the same 500 notes and paged each on its own: in the signed-in first
// minute that was 87% of the bytes, mostly copies (LAUNCH-6, RESEARCH/NV_LAUNCH6_WEB_FIRST_MINUTE_2026_12_05.md).
// Now every relay gets a small first page, the first to answer is paged to the end, and the others are paged on only
// while a page brings a note not in hand. A relay is dropped only on a full page with nothing new (Tidy, LAUNCH-6a).
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { syncFeed, FEED_PAGE } from "../src/net/sync.js"
import { FEED_PROBE } from "../src/net/feed-probe.js"

const sk = generateSecretKey(), follow = getPublicKey(sk)
const now = Math.floor(Date.now() / 1000)
let k = 0
const note = t => finalizeEvent({ kind: 1, created_at: t, tags: [], content: `n${k++}` }, sk)

function route() {
  const stored = new Map()
  return {
    stored,
    async event(e) { if (stored.has(e.id)) return { ok: false, message: "duplicate:" }; stored.set(e.id, e); return { ok: true } },
    async query() { return [] },
  }
}

/** Fake relays: url -> the notes it holds. -> { query for syncFeed, asks: [{ url, limit, until }] } */
function relays(byRelay, delay = {}) {
  const asks = []
  const query = async ([url], f) => {
    asks.push({ url, limit: f.limit, until: f.until })
    await new Promise(r => setTimeout(r, delay[url] ?? 0))
    return byRelay[url].filter(e => f.authors.includes(e.pubkey) && e.created_at >= f.since && (f.until === undefined || e.created_at <= f.until))
      .sort((a, b) => b.created_at - a.created_at).slice(0, f.limit)
  }
  return { query, asks }
}

const run = async (byRelay, delay) => {
  const { query, asks } = relays(byRelay, delay)
  const feed = route(), tally = {}
  await syncFeed({ feed, outbox: route() }, [follow], Object.keys(byRelay), { query, reach: async () => {}, tally })
  return { feed, asks, tally, to: url => asks.filter(a => a.url === url) }
}

test("identical relays: the first is paged to the end, the others stop after one small page", async () => {
  const notes = Array.from({ length: FEED_PAGE * 2 + 40 }, (_, i) => note(now - 100 - i * 30))
  const { feed, to } = await run({ "wss://a": notes, "wss://b": notes, "wss://c": notes }, { "wss://b": 5, "wss://c": 10 })
  assert.equal(feed.stored.size, notes.length)
  assert.equal(to("wss://a").length, 3, "the probe, a full page, then a short one")
  for (const url of ["wss://b", "wss://c"]) assert.deepEqual(to(url), [{ url, limit: FEED_PROBE, until: undefined }], url)
})

test("a relay holding notes the first lacks, spread through the window, is paged to the end", async () => {
  const shared = Array.from({ length: FEED_PAGE * 2 + 40 }, (_, i) => note(now - 100 - i * 30))
  // 30 of B's own, one every 35 notes back: a few per page, far too few to pass a 'low count' rule, and the oldest is
  // in B's last page.
  const own = Array.from({ length: 30 }, (_, i) => note(now - 115 - i * 35 * 30))
  const { feed, to, tally } = await run({ "wss://a": shared, "wss://b": [...shared, ...own] }, { "wss://b": 5 })
  for (const e of [...shared, ...own]) assert.ok(feed.stored.has(e.id), `note at ${now - e.created_at}s ago kept`)
  assert.equal(feed.stored.size, shared.length + own.length)
  const b = to("wss://b")
  assert.equal(b[0].limit, FEED_PROBE, "B is asked a small page first")
  // To its end: B's oldest note of its own (kept, above) is in the last of three pages.
  assert.equal(b.length, 3, "B's probe, a full page, then a short one")
  assert.equal(tally.capped, 0)
})

test("the first relay to send notes leads, whichever is listed first; one that sends nothing never does", async () => {
  const notes = Array.from({ length: FEED_PAGE + 10 }, (_, i) => note(now - 100 - i * 30))
  const { feed, to } = await run({ "wss://down": [], "wss://slow": notes, "wss://fast": notes }, { "wss://slow": 30 })
  assert.equal(feed.stored.size, notes.length)
  assert.equal(to("wss://down").length, 1)
  assert.equal(to("wss://fast").length, 2, "the probe, then a page that comes back short")
  assert.equal(to("wss://slow").length, 1)
})

// 2026-12-24: one bad relay held every group of follows after the first back 8 to 18 s, and the sync line with them.
test("a silent relay holds nothing up: every group is read, counted and reported, and it is asked once, not per group", async () => {
  const keys = Array.from({ length: 250 }, () => generateSecretKey()), follows = keys.map(getPublicKey)
  const notes = keys.map((s, i) => finalizeEvent({ kind: 1, created_at: now - 100 - i, tags: [], content: `g${i}` }, s))
  const feed = route(), said = [], asks = []
  let hang, over = false
  const query = async ([url], f) => {
    asks.push(url)
    if (url === "wss://silent") { if (!over) await new Promise(r => { hang = r }); throw new Error("no EOSE in time") }
    return notes.filter(e => f.authors.includes(e.pubkey) && (f.until === undefined || e.created_at <= f.until)).slice(0, f.limit)
  }
  const done = syncFeed({ feed, outbox: route() }, follows, ["wss://silent", "wss://good"], { query, reach: async () => {}, onProgress: p => said.push(p), behindMs: 20, sleep: async () => {} })
  for (let i = 0; i < 100 && !said.some(p => p.read); i++) await new Promise(r => setTimeout(r, 10))
  assert.equal(feed.stored.size, 250, "every group's notes are in while the silent relay is still silent")
  const read = said.filter(p => p.read)
  assert.deepEqual(read, [{ done: 250, of: 250, stored: 250, read: true }])
  assert.equal(asks.filter(u => u === "wss://silent").length, 1)
  const counts = said.map(p => p.done)
  assert.deepEqual(counts, [...counts].sort((a, b) => a - b), "the count only goes up")
  assert.ok(counts.every(n => n <= 250))
  over = true; hang()
  assert.equal(await done, 250)
  assert.equal(said.at(-1).done, 250, "a group a slow relay settles late isn't counted twice")
  assert.equal(said.filter(p => p.read).length, 1)
})

test("a relay that dies partway through a group doesn't count it as read: the others settle it", async () => {
  const notes = Array.from({ length: FEED_PROBE + 20 }, (_, i) => note(now - 100 - i * 30))
  const said = []
  let other
  const query = async ([url], f) => {
    if (url === "wss://other") { await new Promise(r => { other = r }); return [] }
    if (f.until !== undefined) throw new Error("closed")
    return notes.slice(0, f.limit)
  }
  const done = syncFeed({ feed: route(), outbox: route() }, [follow], ["wss://dies", "wss://other"], { query, reach: async () => {}, onProgress: p => said.push(p), behindMs: 5, sleep: async () => {} })
  await new Promise(r => setTimeout(r, 40))
  assert.ok(said.every(p => p.done === 0 && !p.read))
  other(); await done
  assert.equal(said.at(-1).done, 1)
})

test("good relays: no early 'read', and every relay's notes are in when the sync ends", async () => {
  const a = Array.from({ length: 30 }, (_, i) => note(now - 100 - i * 30)), b = [note(now - 5000)]
  const said = [], feed = route(), { query } = relays({ "wss://a": a, "wss://b": [...a, ...b] }, { "wss://b": 20 })
  assert.equal(await syncFeed({ feed, outbox: route() }, [follow], ["wss://a", "wss://b"], { query, reach: async () => {}, onProgress: p => said.push(p) }), 31)
  assert.ok(said.every(p => !p.read))
})

test("a group counts only once its notes are saved, whichever relay's copy is being written", async () => {
  const notes = Array.from({ length: 20 }, (_, i) => note(now - 100 - i)), feed = route(), said = []
  const slowly = { ...feed, event: async e => { await new Promise(r => setTimeout(r, 40)); return feed.event(e) } }
  const { query } = relays({ "wss://a": notes, "wss://b": notes }, { "wss://b": 5 })
  let first
  await syncFeed({ feed: slowly, outbox: route() }, [follow], ["wss://a", "wss://b"], { query, reach: async () => {}, onProgress: p => said.push([p.done, p.stored]), onFirstPage: () => { first = feed.stored.size } })
  assert.equal(first, 20, "the first page is there to be read")
  assert.ok(said.every(([done, stored]) => !done || stored === 20), JSON.stringify(said))
})
