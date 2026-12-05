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
