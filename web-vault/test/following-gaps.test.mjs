// The Following missing-notes fix (Logen 6b349b81 / a2e2e9de, RESEARCH/NV_FOLLOWING_GAPS_WEB_2026_12_10.md): at most
// 100 authors per REQ, a scroll-back point per relay with an overlap, relay errors and "slow down" counted as failures
// (retried, the point kept), failed outbox relays swapped for the follow's next relay, Older from each relay's own
// point, and the public-relays choice. Stubbed relays and storage: nothing is reached.
import test from "node:test"
import assert from "node:assert/strict"
import { syncFeed, FEED_AUTHORS_PER_REQ, OUTBOX_TRIES } from "../src/net/sync.js"
import { askRelay, OVER_LIMIT } from "../src/net/relay-ask.js"
import { relayMarks, relaySince, FEED_OVERLAP_S, FEED_FIRST_WINDOW_S } from "../src/net/feed-marks.js"
import { AVOID_MS, avoidedRelays, noteRelayFailure, noteRelayOk } from "../src/net/relay-health.js"
import { fetchOlder, olderPoints, OLDER_PAGE, OLDER_WINDOW_DEPTH } from "../src/net/feed-older.js"
import { publicFallbackOn, setPublicFallback, onPublicFallback } from "../src/net/public-fallback.js"
import { pool } from "../src/net/pool.js"
import { listOf } from "../src/net/relay-directory.js"
import { outboxPlan } from "../src/net/feed-outbox-plan.js"

const pk = n => String(n).padStart(64, "0")
const memStorage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), m } }
const nowS = () => Math.floor(Date.now() / 1000)
const note = (id, author, t = nowS() - 60) => ({ id: String(id).padStart(64, "0"), pubkey: author, kind: 1, created_at: t, tags: [], content: "", sig: "" })
const vaultOf = () => {
  const stored = new Map()
  return { stored, feed: { query: async () => [], event: async e => { stored.set(e.id, e); return { ok: true, message: "" } } } }
}

/** A pool whose subscribeEose plays `script(url, filter, params)`: "eose", "closed: <why>", "silent", or events then eose. */
const fakePool = script => ({
  subscribeEose: (urls, filter, params) => {
    const sub = { closed: false, close(why) { if (sub.closed) return; sub.closed = true; params.onclose?.([{ url: urls[0], reason: why ?? "closed by caller" }]) } }
    queueMicrotask(() => {
      const r = script(urls[0], filter)
      if (r === "silent") return
      if (Array.isArray(r)) { r.forEach(e => params.onevent(e)); return sub.close("closed automatically on eose") }
      sub.close(r === "eose" ? "closed automatically on eose" : r)
    })
    return sub
  },
})

test("askRelay: only a real EOSE is an answer; a CLOSED, a refusal or no EOSE in time rejects with what came", async () => {
  const evs = [note(1, pk(1))]
  assert.deepEqual(await askRelay("wss://a", {}, { pool: fakePool(() => evs) }), evs)
  const closed = await askRelay("wss://a", {}, { pool: fakePool(() => "rate-limited: slow down") }).catch(e => e)
  assert.equal(closed.reason, "rate-limited: slow down")
  assert.equal(closed.relay, "wss://a")
  const refused = await askRelay("wss://a", {}, { pool: fakePool(() => "dead relay skipped: wss://a") }).catch(e => e)
  assert.match(refused.message, /dead relay skipped/)
  const t0 = Date.now()
  const silent = await askRelay("wss://a", {}, { maxWait: 50, pool: fakePool(() => "silent") }).catch(e => e)
  assert.equal(silent.reason, "no EOSE in time")
  assert.ok(Date.now() - t0 < 1000)
})

test("askRelay: a relay that ignores the limit is closed a little past it, and what came is its answer (bad relays, item 7)", async () => {
  const flood = Array.from({ length: 12_000 }, (_, i) => note(i, pk(1)))
  let closed = 0, sent = 0
  const pool = { subscribeEose: (urls, f, params) => {
    const sub = { close() { closed++ } }
    queueMicrotask(() => { for (const e of flood) { if (closed) break; sent++; params.onevent(e) } })
    return sub
  } }
  const got = await askRelay("wss://a", { limit: 100 }, { pool })
  assert.equal(got.length, 100 + OVER_LIMIT)
  assert.equal(sent, 100 + OVER_LIMIT, "closed there, not read to the end")
  assert.equal(closed, 1)
  // Exactly the limit, a little more, or no limit asked: nothing is cut.
  for (const [n, limit] of [[100, 100], [100 + OVER_LIMIT - 1, 100], [5000, undefined]])
    assert.equal((await askRelay("wss://a", limit ? { limit } : {}, { pool: fakePool(() => flood.slice(0, n)) })).length, n)
})

test("syncFeed: a flooding relay takes nothing from the others and isn't asked again and again (bad relays, item 7)", async () => {
  const t = nowS(), flood = Array.from({ length: 12_000 }, (_, i) => note(100_000 + i, pk(i % 150 + 1), t - 100 - (i * 7919) % 160_000)) // in no order
  const good = Array.from({ length: 620 }, (_, i) => note(i + 1, pk(2), t - 60 - i * 100))
  const page = (all, f) => all.filter(e => f.authors.includes(e.pubkey) && e.created_at >= f.since && e.created_at <= (f.until ?? Infinity)).slice(0, f.limit)
  const asks = { "wss://flood": 0, "wss://good": 0 }, tally = {}, storage = memStorage(), marks = relayMarks("me", { storage })
  const p = { subscribeEose: (urls, f, params) => {
    asks[urls[0]]++
    const sub = { closed: false, close(why) { if (sub.closed) return; sub.closed = true; params.onclose([{ url: urls[0], reason: why }]) } }
    // The flood ignores the filter; the pool only passes on what matches it.
    queueMicrotask(() => { for (const e of urls[0] === "wss://flood" ? page(flood, { ...f, limit: undefined }) : page(good, f)) { if (sub.closed) return; params.onevent(e) } sub.close("closed automatically on eose") })
    return sub
  } }
  const v = vaultOf()
  await syncFeed(v, Array.from({ length: 150 }, (_, i) => pk(i + 1)), ["wss://flood", "wss://good"], { query: ([u], f, o) => askRelay(u, f, { ...o, pool: p }), reach: async () => {}, marks, tally, sleep: async () => {} })
  assert.equal(good.filter(e => v.stored.has(e.id)).length, good.length)
  assert.ok(v.stored.size < good.length + 2 * (100 + OVER_LIMIT) + 1, `${v.stored.size} saved, not all 12,000`)
  assert.ok(asks["wss://flood"] <= 2, `${asks["wss://flood"]} asks`)
  assert.equal(tally.relaysFailed, 1)
  assert.equal(marks.get("wss://flood"), null, "its point stays: it is asked for the stretch again next time")
})

test("syncFeed: a relay that ignores the limit but answers newest first is read to its end (bad relays, item 7)", async () => {
  const t = nowS(), all = Array.from({ length: 2500 }, (_, i) => note(i + 1, pk(1), t - 60 - i * 10)), v = vaultOf(), tally = {}
  const p = fakePool((_u, f) => all.filter(e => e.created_at >= f.since && e.created_at <= (f.until ?? Infinity)))
  await syncFeed(v, [pk(1)], ["wss://a"], { query: ([u], f, o) => askRelay(u, f, { ...o, pool: p }), reach: async () => {}, marks: relayMarks(null, { storage: memStorage() }), tally })
  assert.equal(v.stored.size, all.length)
  assert.equal(tally.relaysFailed, 0)
})

test("syncFeed: a note with a fractional time is skipped, the rest of its page is saved and the paging goes on (bad relays, item 8)", async () => {
  const t = nowS(), all = Array.from({ length: 700 }, (_, i) => note(i + 1, pk(1), t - 60 - i * 10))
  all[3] = { ...all[3], created_at: all[3].created_at + 0.5 }
  all[99] = { ...all[99], created_at: all[99].created_at + 0.5 } // the last of the first page: its `until` must not come from it
  const untils = [], v = vaultOf(), storage = memStorage(), marks = relayMarks("me", { storage })
  const query = async ([url], f) => { if (f.until !== undefined) untils.push(f.until); return all.filter(e => e.created_at >= f.since && e.created_at <= (f.until ?? Infinity)).slice(0, f.limit) }
  await syncFeed(v, [pk(1)], ["wss://a"], { query, reach: async () => {}, marks })
  assert.equal(v.stored.size, 698)
  assert.ok(!v.stored.has(all[3].id) && !v.stored.has(all[99].id))
  assert.ok(untils.length && untils.every(Number.isInteger), untils.join())
  assert.ok(Number.isInteger(marks.get("wss://a")))
})

test("a relay's start: its point less the overlap; with none, two days back (or from the newest note, if older)", () => {
  const now = 2_000_000_000
  assert.equal(relaySince(now - 120, { top: now - 5, now }), now - 120 - FEED_OVERLAP_S)
  assert.equal(relaySince(null, { top: now - 5, now }), now - FEED_FIRST_WINDOW_S - FEED_OVERLAP_S)
  assert.equal(relaySince(null, { top: now - 9 * 86400, now }), now - 9 * 86400 - FEED_OVERLAP_S)
  assert.equal(relaySince(null, { top: null, now }), now - FEED_FIRST_WINDOW_S - FEED_OVERLAP_S)
  assert.equal(relaySince(now - 120, { top: null, now }), now - FEED_FIRST_WINDOW_S - FEED_OVERLAP_S, "an empty vault ignores old points")
  const storage = memStorage(), m = relayMarks("me", { storage })
  m.set(["wss://a"], now)
  assert.equal(relayMarks("me", { storage }).get("wss://a"), now)
  assert.equal(relayMarks("other", { storage }).get("wss://a"), null)
  relayMarks(null, { storage }).set(["wss://b"], now)
  assert.equal(storage.m.size, 1, "no account keeps nothing")
})

test("a failed relay is avoided for a while, longer each time in a row; one good answer clears it", () => {
  const storage = memStorage(), t = 1_000_000
  noteRelayFailure("wss://slow", { now: t, storage })
  assert.ok(avoidedRelays({ now: t + 1, storage }).has("wss://slow"))
  assert.ok(!avoidedRelays({ now: t + AVOID_MS[0], storage }).has("wss://slow"))
  noteRelayFailure("wss://slow", { now: t + AVOID_MS[0], storage })
  assert.ok(avoidedRelays({ now: t + AVOID_MS[0] + AVOID_MS[1] - 1, storage }).has("wss://slow"), "the second step is longer")
  noteRelayOk("wss://slow", { storage })
  assert.equal(avoidedRelays({ now: t + AVOID_MS[0] + 1, storage }).size, 0)
})

test("syncFeed: at most 100 authors per REQ; each relay from its own point; a relay that answers moves its point", async () => {
  const follows = Array.from({ length: 250 }, (_, i) => pk(i + 1))
  const asks = []
  const query = async ([url], f) => { asks.push({ url, n: f.authors.length, since: f.since }); return [] }
  const storage = memStorage(), marks = relayMarks("me", { storage })
  const before = nowS()
  marks.set(["wss://b"], before - 600)
  const held = vaultOf()
  held.feed.query = async () => [note("h", follows[0], before - 30)] // something held: the points count
  await syncFeed(held, follows, ["wss://a", "wss://b"], { query, reach: async () => {}, marks })
  assert.ok(asks.every(a => a.n <= FEED_AUTHORS_PER_REQ))
  assert.deepEqual(asks.filter(a => a.url === "wss://a").map(a => a.n), [100, 100, 50])
  assert.ok(asks.filter(a => a.url === "wss://a").every(a => a.since <= before - FEED_FIRST_WINDOW_S - FEED_OVERLAP_S + 1), "no point: two days and the overlap")
  assert.ok(asks.filter(a => a.url === "wss://b").every(a => a.since === before - 600 - FEED_OVERLAP_S), "b from its own point")
  const after = relayMarks("me", { storage })
  // Nothing sent: the points move only as far as the newest note Haven holds (never past a note anyone sent).
  assert.ok(after.get("wss://a") === before - 30 && after.get("wss://b") === before - 30, "both answered: both points moved")
})

test("syncFeed: a relay saying \"slow down\" is asked once more, then counted failed; its point stays and it isn't asked again this sync", async () => {
  const follows = Array.from({ length: 250 }, (_, i) => pk(i + 1))
  let wineAsks = 0, slept = 0
  const query = async ([url], f) => {
    if (url === "wss://wine") { wineAsks++; throw Object.assign(new Error("rate-limited: slow down"), { events: [note(`w${wineAsks}`, f.authors[0])] }) }
    return [note(`a${f.authors[0].slice(-3)}`, f.authors[0])]
  }
  const storage = memStorage(), marks = relayMarks("me", { storage }), tally = {}
  const was = nowS() - 600
  marks.set(["wss://wine"], was)
  const vault = vaultOf()
  await syncFeed(vault, follows, ["wss://a", "wss://wine"], { query, reach: async () => {}, marks, tally, sleep: async () => { slept++ } })
  assert.equal(wineAsks, 2, "the first page and its one retry; the other groups skip it")
  assert.equal(slept, 1)
  assert.equal(tally.relaysFailed, 1)
  assert.equal(relayMarks("me", { storage }).get("wss://wine"), was, "a failed relay keeps its point")
  assert.ok(relayMarks("me", { storage }).get("wss://a") > was)
  assert.ok(vault.stored.has(String("w1").padStart(64, "0")), "what came before the failure is kept")
})

test("syncFeed: a failed outbox relay is avoided, and its follows are read from the plan made without it, in the same sync", async () => {
  const storage = globalThis.localStorage
  const asks = []
  const query = async ([url], f) => { asks.push([url, f.authors]); if (url === "wss://down.example.com") throw new Error("connection failed"); return [] }
  let plans = 0
  const outboxes = () => (++plans === 1
    ? new Map([["wss://down.example.com", [pk(1), pk(2)]], ["wss://up.example.com", [pk(3)]]])
    : new Map([["wss://next.example.com", [pk(1)]], ["wss://up.example.com", [pk(2), pk(3)]], ["wss://other.example.com", [pk(9)]]]))
  await syncFeed(vaultOf(), [pk(1), pk(2), pk(3)], ["wss://mine"], { query, reach: async () => {}, outboxes, sleep: async () => {} })
  assert.equal(plans, 2)
  assert.deepEqual(asks.filter(([u]) => u === "wss://next.example.com").map(([, a]) => a), [[pk(1)]], "only the follows the failed relay had")
  assert.deepEqual(asks.filter(([u]) => u === "wss://up.example.com").map(([, a]) => a), [[pk(3)], [pk(2)]], "a relay already read is asked only about the follows it wasn't")
  assert.ok(!asks.some(([u]) => u === "wss://other.example.com"))
  if (storage) assert.ok(avoidedRelays().has("wss://down.example.com"))
  noteRelayOk("wss://down.example.com")
})

test("Older: each relay from its own point; one read below the screen is skipped, one with nothing older isn't asked again", async () => {
  const follows = Array.from({ length: 150 }, (_, i) => pk(i + 1))
  const asks = []
  const full = (from, author) => Array.from({ length: OLDER_PAGE }, (_, i) => note(`${from}-${author.slice(-3)}-${i}`, author, from - 10 - i))
  const query = async ([url], f) => {
    asks.push({ url, until: f.until, first: f.authors[0], n: f.authors.length })
    if (url === "wss://deep") return full(f.until, f.authors[0]) // always a full page
    return [note(`s${asks.length}`, f.authors[0], f.until - 5)] // a short page: nothing older after it
  }
  const vault = vaultOf(), points = olderPoints()
  await fetchOlder({ vault, follows, relays: ["wss://deep", "wss://short"], plan: new Map([["wss://out.example.com", [pk(140)]]]), until: 10_000, points, query })
  assert.deepEqual(asks.map(a => [a.url, a.n]).sort(), [["wss://deep", 100], ["wss://deep", 50], ["wss://out.example.com", 1], ["wss://short", 100], ["wss://short", 50]].sort())
  assert.ok(asks.every(a => a.until === 10_000))
  asks.length = 0
  // The screen's last note is now above deep's point: deep is read below it already, short has nothing older.
  await fetchOlder({ vault, follows, relays: ["wss://deep", "wss://short"], plan: new Map(), until: 9_995, points, query })
  assert.equal(asks.length, 0)
  // Further down than deep has been read: deep goes on from its own point, not from the screen's.
  await fetchOlder({ vault, follows, relays: ["wss://deep", "wss://short"], plan: new Map(), until: 9_000, points, query })
  assert.deepEqual(asks.map(a => [a.url, a.until]), [["wss://deep", 10_000 - 10 - (OLDER_PAGE - 1) - 1], ["wss://deep", 10_000 - 10 - (OLDER_PAGE - 1) - 1]])
})

test("Older: a relay that fails keeps its point and is asked again next time", async () => {
  let fail = true, asks = 0
  const query = async () => { asks++; if (fail) throw new Error("no EOSE in time"); return [] }
  const points = olderPoints()
  assert.equal(await fetchOlder({ vault: vaultOf(), follows: [pk(1)], relays: ["wss://a"], plan: null, until: 5_000, points, query }), 1)
  fail = false
  await fetchOlder({ vault: vaultOf(), follows: [pk(1)], relays: ["wss://a"], plan: null, until: 4_000, points, query })
  assert.equal(asks, 2)
})

test("the public-relays choice: on by default; turned off it stays off and is heard", () => {
  const storage = memStorage()
  assert.equal(publicFallbackOn(storage), true)
  const heard = []
  const off = onPublicFallback(v => heard.push(v))
  setPublicFallback(false, storage)
  assert.equal(publicFallbackOn(storage), false)
  setPublicFallback(true, storage)
  assert.equal(publicFallbackOn(storage), true)
  off()
  assert.deepEqual(heard, [false, true])
})

test("the public relays turn on once for a device that said Not now to the old card (2026-12-11)", () => {
  const storage = memStorage()
  storage.setItem("nv-public-fallback", "0")
  assert.equal(publicFallbackOn(storage), true)
  setPublicFallback(false, storage)
  assert.equal(publicFallbackOn(storage), false, "after the one-time switch, off stays off")
})

test("nos.lol is dead everywhere: never dialled, never an outbox pick (Logen 2026-11-29)", () => {
  const fresh = new pool.constructor()
  assert.match(fresh.refuse("wss://nos.lol") ?? "", /dead relay skipped/)
  assert.equal(fresh.allowOutboxRelays, undefined, "no way back in through the outbox plan")
  const plan = outboxPlan(["a", "b"], new Map([["a", ["wss://nos.lol", "wss://x.example.com"]], ["b", ["wss://nos.lol"]]]), [])
  assert.deepEqual([...plan], [["wss://x.example.com", ["a"]]])
  assert.deepEqual(plan.noList, ["b"], "a list naming only nos.lol is no usable list")
})

test("a relay cut at the page cap keeps its point; points never pass the newest note sent (a fast clock) (Tron, #3467)", async () => {
  const storage = memStorage(), marks = relayMarks("me", { storage })
  const was = nowS() - 3000
  marks.set(["wss://busy", "wss://calm"], was)
  let k = 0
  const query = async ([url], f) => url === "wss://busy"
    ? Array.from({ length: f.limit }, () => note(`b${k++}`, f.authors[0], (f.until ?? nowS()) - 1 - (k % 3)))
    : [note(`c${k++}`, f.authors[0], nowS() - 4000)] // its newest note is older than the sync's start
  const held = vaultOf()
  held.feed.query = async () => [note("h", pk(1), was - 10)]
  const tally = {}
  await syncFeed(held, [pk(1)], ["wss://busy", "wss://calm"], { query, reach: async () => {}, marks, tally, sleep: async () => {} })
  assert.ok(tally.capped >= 1)
  const after = relayMarks("me", { storage })
  assert.equal(after.get("wss://busy"), was, "cut at the cap: its point stays")
  assert.ok(after.get("wss://calm") <= nowS() && after.get("wss://calm") >= was, "moved, but not past now")
  // A browser clock an hour fast: the point is the newest note sent, not the clock.
  const s2 = memStorage(), m2 = relayMarks("me", { storage: s2 })
  m2.set(["wss://calm"], was)
  const real = nowS(), newest = real - 100
  const realNow = Date.now
  Date.now = () => realNow() + 3600_000
  try {
    await syncFeed(held, [pk(1)], ["wss://calm"], { query: async ([u], f) => [note(`f${k++}`, f.authors[0], newest)], reach: async () => {}, marks: m2, sleep: async () => {} })
  } finally { Date.now = realNow }
  assert.equal(relayMarks("me", { storage: s2 }).get("wss://calm"), newest)
})

test("a point later than now (a clock that ran fast) counts as no point (Tron, #3467)", () => {
  const now = nowS()
  assert.equal(relaySince(now + 7200, { top: now - 5, now }), now - FEED_FIRST_WINDOW_S - FEED_OVERLAP_S)
  assert.equal(relaySince(now, { top: now - 5, now }), now - FEED_OVERLAP_S)
})

test("Older: a full page out of order isn't stepped past; that stretch is read by time windows (Tron, #3467)", async () => {
  const author = pk(1)
  // The relay holds 300 notes, one a second below 10_000. Asked without `since` it sends some other 100, out of order:
  // the newest 50 and 50 from far down, so stepping past that page's oldest would skip 200.
  const all = Array.from({ length: 300 }, (_, i) => note(`o${i}`, author, 9_999 - i))
  const asks = []
  const query = async (_r, f) => {
    asks.push({ since: f.since, until: f.until })
    const in_ = all.filter(e => e.created_at <= f.until && (f.since === undefined || e.created_at >= f.since))
    if (f.since === undefined) return [...in_.slice(250, 300), ...in_.slice(0, 50)] // out of order
    return in_.slice(0, f.limit)
  }
  const vault = vaultOf(), points = olderPoints()
  assert.equal(await fetchOlder({ vault, follows: [author], relays: ["wss://snort"], plan: null, until: 10_000, points, query }), 0)
  assert.equal(vault.stored.size, 300, "every note in the stretch was read")
  assert.equal(points.get(`wss://snort|${author}`), all[299].created_at - 1)
  assert.ok(asks.length <= 2 ** (OLDER_WINDOW_DEPTH + 1), `bounded REQs (${asks.length})`)
  // A stretch still full at the deepest window moves the point only as far as was read through.
  const dense = Array.from({ length: 5000 }, (_, i) => note(`d${i}`, author, 9_999 - Math.floor(i / 2)))
  const q2 = async (_r, f) => {
    const in_ = dense.filter(e => e.created_at <= f.until && (f.since === undefined || e.created_at >= f.since))
    return f.since === undefined ? [...in_.slice(4950), ...in_.slice(0, 50)] : in_.slice(0, f.limit) // out of order
  }
  const p2 = olderPoints()
  await fetchOlder({ vault: vaultOf(), follows: [author], relays: ["wss://snort"], plan: null, until: 10_000, points: p2, query: q2 })
  const pt = p2.get(`wss://snort|${author}`)
  assert.ok(pt > dense.at(-1).created_at && pt < 10_000, `stopped part way (${pt})`)
})

test("syncFeed: past a run of dead relays at the front of a follow's list, their posts come in the same sync", async () => {
  const F = pk(1), dead = n => Array.from({ length: n }, (_, i) => `wss://dead${i}.example.com`)
  const run = async n => {
    const urls = [...dead(n), "wss://live1.example.com", "wss://live2.example.com"], asked = [], down = new Set()
    const v = vaultOf()
    const outboxes = () => { for (const u of asked) if (u.includes("dead")) down.add(u); const next = urls.filter(u => !down.has(u)).slice(0, 2); return new Map(next.map(u => [u, [F]])) }
    await syncFeed(v, [F], ["wss://mine"], { outboxes, sleep: async () => {}, reach: async () => {}, query: async ([url]) => {
      if (url === "wss://mine") return []
      asked.push(url)
      if (url.includes("dead")) throw new Error("refused")
      return [note(1, F)]
    } })
    return { stored: v.stored.size, asked: new Set(asked).size }
  }
  assert.deepEqual(await run(2), { stored: 1, asked: 4 })
  assert.deepEqual(await run(9), { stored: 1, asked: 10 }, "9 dead: the tenth has them")
  assert.deepEqual(await run(20), { stored: 0, asked: OUTBOX_TRIES }, "one sync asks no more than this many")
})

test("the directory keeps 30 of the relays someone posts to, and 8 of the ones they read", () => {
  const urls = Array.from({ length: 40 }, (_, i) => `wss://r${i}.example.com`)
  const l = listOf({ tags: urls.map(u => ["r", u]) })
  assert.deepEqual([l.write.length, l.read.length], [30, 8])
  assert.equal(l.write[29], urls[29], "in their own order")
})
