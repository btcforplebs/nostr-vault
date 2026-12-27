// One extra relay read for one account (net/dm-extra-read.js): paging, how far the mark moves, and what is never sent.
// Played sockets and throwaway keys only.
import "./support/no-network.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey } from "nostr-tools/pure"
import { readExtraRelay, RECENT } from "../src/net/dm-extra-read.js"

const ME = "c".repeat(64), sk = generateSecretKey(), NOW = 1_800_000_000
const ev = (created_at, content = "", kind = 1059, tags = [["p", ME]]) => finalizeEvent({ kind, created_at, tags, content }, sk)
const frames = JSON.stringify

/** A relay over `events`: `answer(filter, id, send, ws, n)` takes an ask over. */
function relay(events, { cap = 500, answer } = {}) {
  const log = { sent: [], opened: 0, closed: 0, asks: [] }
  class WS {
    constructor(url) { this.url = url; log.opened++; setTimeout(() => this.onopen?.()) }
    send(raw) {
      const m = JSON.parse(raw); log.sent.push(m)
      if (m[0] !== "REQ") return
      const [, id, f] = m, send = x => this.onmessage?.({ data: typeof x === "string" ? x : frames(x) })
      log.asks.push(f)
      setTimeout(() => {
        const hits = events.filter(e => e.created_at >= (f.since ?? 0) && e.created_at <= (f.until ?? Infinity)).sort((a, b) => b.created_at - a.created_at).slice(0, Math.min(cap, f.limit))
        const usual = () => { for (const e of hits) send(["EVENT", id, e]); send(["EOSE", id]) }
        if (answer) answer({ f, id, send, ws: this, n: log.asks.length, hits, usual }); else usual()
      })
    }
    close() { if (!this.shut) { this.shut = true; log.closed++; setTimeout(() => this.onclose?.()) } }
  }
  return { WS, log }
}
const none = { through: 0, at: 0, top: 0, until: 0 }
async function read(r, { mark = none, save, ...o } = {}) {
  const kept = [], marks = []
  let error = null
  await readExtraRelay("wss://r.example", ME, { mark, setMark: m => marks.push({ ...m }), save: save ?? (async evs => { kept.push(...evs); return true }), WS: r.WS, clock: () => NOW * 1000, quietMs: 60, dialMs: 60, ...o }).catch(e => { error = e })
  return { kept, marks, error, last: marks.at(-1) }
}

test("a relay that sends fewer than asked for is read to the end, then marked", async () => {
  const r = relay(Array.from({ length: 23 }, (_, i) => ev(NOW - i * 100, `${i}`)), { cap: 5 })
  const got = await read(r)
  assert.equal(got.error, null)
  assert.equal(new Set(got.kept.map(e => e.id)).size, 23)
  assert.deepEqual(got.last, { through: NOW, at: NOW, top: 0, until: 0 })
  assert.deepEqual(r.log.asks[0], { kinds: [4, 1059], "#p": [ME], limit: 500 })
  assert.ok(r.log.sent.every(m => m[0] === "REQ" || m[0] === "CLOSE"))
  assert.ok(r.log.asks.every(f => !f.ids))
  assert.equal(r.log.closed, 1)
})

test("many messages in one second don't hide the older ones", async () => {
  const r = relay([...Array.from({ length: 5 }, (_, i) => ev(NOW - 50, `s${i}`)), ev(NOW - 90, "older")], { cap: 5 })
  const got = await read(r)
  assert.ok(got.kept.some(e => e.content === "older"))
})

test("the next check starts 54 h before the last one", async () => {
  const r = relay([])
  await read(r, { mark: { ...none, through: NOW - 5000, at: NOW - 5000 } })
  assert.equal(r.log.asks[0].since, NOW - 5000 - RECENT)
})

test("a mark from a clock that was ahead: all of it is read again", async () => {
  const r = relay([])
  await read(r, { mark: { ...none, through: NOW + 9000, at: NOW + 9000 } })
  assert.equal(r.log.asks[0].since, undefined)
})

test("a message that couldn't be kept: the rest is tried, the mark stays", async () => {
  const r = relay([ev(NOW - 1), ev(NOW - 2)])
  const got = await read(r, { save: async () => false })
  assert.equal(got.error.why, "store")
  assert.deepEqual(got.marks, [])
})

test("cut off, silent, closed or flooded: what came is kept and the mark stays", async () => {
  const one = ev(NOW - 1, "came")
  const ways = {
    dropped: ({ send, id, ws }) => { send(["EVENT", id, one]); ws.onclose() },
    silent: ({ send, id }) => send(["EVENT", id, one]),
    closed: ({ send, id }) => { send(["EVENT", id, one]); send(["CLOSED", id, "error: busy"]) },
    flood: ({ send, id }) => { send(["EVENT", id, one]); for (let i = 0; i < 5000; i++) send(["EVENT", id, { id: "x" }]); send(["EOSE", id]) },
    huge: ({ send, id }) => { send(["EVENT", id, one]); send(["EVENT", id, { x: "y".repeat(17 << 20) }]); send(["EOSE", id]) },
  }
  for (const [name, answer] of Object.entries(ways)) {
    const got = await read(relay([], { answer }))
    assert.equal(got.error?.why, "relay", name)
    assert.deepEqual(got.kept.map(e => e.content), ["came"], name)
    assert.deepEqual(got.marks, [], name)
  }
})

test("oldest first is no answer to go by, but one kind after the other is fine", async () => {
  const list = Array.from({ length: 12 }, (_, i) => ev(NOW - 1000 + i, `${i}`))
  const bad = await read(relay(list, { answer: ({ send, id }) => { for (const e of list) send(["EVENT", id, e]); send(["EOSE", id]) } }))
  assert.equal(bad.error.why, "relay"); assert.equal(bad.kept.length, 12); assert.deepEqual(bad.marks, [])
  const two = [...Array.from({ length: 12 }, (_, i) => ev(NOW - 5000 - i, `${i}`, 4)), ...Array.from({ length: 12 }, (_, i) => ev(NOW - i, `w${i}`))]
  const fine = await read(relay(two, { answer: ({ f, send, id, hits }) => { for (const e of f.until ? hits : two) send(["EVENT", id, e]); send(["EOSE", id]) } }))
  assert.equal(fine.error, null)
})

test("broken frames, forged and unasked-for events are passed over and block nothing", async () => {
  const good = ev(NOW - 5, "good"), forged = { ...ev(NOW - 4, "forged"), content: "other" }, other = ev(NOW - 3, "not mine", 1059, [["p", "d".repeat(64)]])
  const r = relay([], { answer: ({ f, send, id }) => {
    if (f.until) { if (f.until === NOW - 5) send(["EVENT", id, good]); return send(["EOSE", id]) }
    send("{not json"); send(["EVENT", id, null]); send(["EVENT", id, { id: 5, tags: [["p", ME]] }]); send(["AUTH", "challenge"]); send(["EVENT", "else", ev(NOW)])
    for (const e of [other, forged, good]) send(["EVENT", id, e]); send(["EOSE", id]) } })
  const got = await read(r)
  assert.equal(got.error, null)
  assert.deepEqual([...new Set(got.kept.map(e => e.content))], ["good"])
  assert.equal(got.last.through, NOW)
  assert.ok(r.log.sent.every(m => m[0] !== "AUTH"))
})

test("a relay that ignores `until` doesn't count as read to the end", async () => {
  const list = Array.from({ length: 5 }, (_, i) => ev(NOW - i, `${i}`))
  const got = await read(relay(list, { answer: ({ send, id }) => { for (const e of list) send(["EVENT", id, e]); send(["EOSE", id]) } }))
  assert.equal(got.error?.why, "relay")
  assert.ok(!got.marks.some(m => m.through))
})

test("a first read cut short goes on from there, after what is new", async () => {
  const all = Array.from({ length: 12 }, (_, i) => ev(NOW - i * 86400, `${i}`))
  const first = await read(relay(all, { cap: 4, answer: ({ n, ws, usual }) => (n === 3 ? ws.onclose() : usual()) }))
  assert.equal(first.error.why, "relay")
  assert.equal(first.last.through, 0); assert.equal(first.last.until, all[6].created_at)
  const r = relay(all, { cap: 4 })
  const next = await read(r, { mark: first.last, clock: () => (NOW + 7200) * 1000 })
  assert.equal(r.log.asks[0].since, NOW - RECENT)
  assert.ok(r.log.asks.some(f => f.until === all[6].created_at))
  assert.equal(new Set([...first.kept, ...next.kept].map(e => e.id)).size, 12)
  assert.equal(next.last.through, NOW + 7200)
})

test("a sign-in wish is told apart, whatever word stands before it", async () => {
  for (const why of ["auth-required: x", "ERROR: auth-required: x", "restricted: members", "ERROR: restricted: x"]) {
    const got = await read(relay([], { answer: ({ send, id }) => send(["CLOSED", id, why]) }))
    assert.equal(got.error.why, "sign-in", why)
  }
})

test("leaving, or no longer allowed, stops it: no more asks, the line closed", async () => {
  const all = Array.from({ length: 12 }, (_, i) => ev(NOW - i, `${i}`)), ctl = new AbortController()
  const r = relay(all, { cap: 4, answer: ({ n, usual }) => { if (n === 2) ctl.abort(); else usual() } })
  const got = await read(r, { signal: ctl.signal })
  assert.equal(got.error.why, "stopped"); assert.equal(r.log.asks.length, 2); assert.equal(r.log.closed, 1)
  assert.ok(!got.marks.some(m => m.through))
  let n = 0
  const r2 = relay(all, { cap: 4 }), not = await read(r2, { mayAsk: () => ++n < 2 })
  assert.equal(not.error.why, "stopped"); assert.equal(r2.log.asks.length, 1)
  const gone = new AbortController(); gone.abort()
  const r3 = relay(all); await read(r3, { signal: gone.signal })
  assert.equal(r3.log.opened, 0)
})

test("no connection in time", async () => {
  class Dead { close() {} }
  assert.equal((await read({ WS: Dead })).error.why, "relay")
})

/** Reads `stored` from a relay with a page size of 100. `live(n)`: what arrives in the middle of answer n. `perKind`: each
 *  kind has its own 100, one kind after the other, or all by date (`mixed`). -> how many are missing after one check. */
async function missing(stored, { live = () => null, perKind = false, mixed = false, verify = () => true } = {}) {
  const newest = list => list.sort((a, b) => b.created_at - a.created_at)
  const r = relay([], { answer: ({ f, id, send, n }) => {
    const hits = stored.filter(e => e.created_at <= (f.until ?? Infinity)), kinds = perKind ? f.kinds.map(k => hits.filter(e => e.kind === k)) : [hits]
    let page = kinds.flatMap(of => newest([...of]).slice(0, 100))
    if (mixed) page = newest(page)
    const l = live(n); if (l) page.splice(page.length >> 1, 0, l)
    for (const e of page) send(["EVENT", id, e]); send(["EOSE", id])
  } })
  const got = await read(r, { verify }), ids = new Set(got.kept.map(e => e.id))
  assert.equal(got.error, null); assert.equal(got.last.through, NOW)
  assert.ok(r.log.asks.length < 40, `${r.log.asks.length} asks`)
  return stored.filter(e => !ids.has(e.id)).length
}
let made = 0
const many = (n, step, kind = 1059) => Array.from({ length: n }, (_, i) => ({ id: (++made).toString(16).padStart(64, "0"), pubkey: "b".repeat(64), kind, created_at: NOW - 10 - i * step, tags: [["p", ME]], content: "", sig: "" }))

test("one message with an old date, live or forged, hides none of those in between", async () => {
  const old = () => ({ ...many(1, 0)[0], created_at: NOW - 60 * 86400, content: "old" })
  for (const page of [1, 2, 3]) assert.equal(await missing(many(1000, 3600), { live: n => (n === page ? old() : null) }), 0, `page ${page}`)
  assert.equal(await missing(many(1000, 3600), { live: n => (n === 1 ? old() : null), verify: e => e.content !== "old" }), 0, "forged")
})

test("a relay with a limit for each kind: the busy kind isn't skipped where the quiet one reaches further back", async () => {
  for (const mixed of [false, true]) for (const [wraps, old] of [[many(600, 60), many(300, 86400, 4)], [many(300, 86400), many(600, 60, 4)], [many(600, 60), many(20, 86400, 4)]])
    assert.equal(await missing([...wraps, ...old], { perKind: true, mixed }), 0, `${wraps.length} wraps, ${old.length} kind 4, ${mixed ? "by date" : "by kind"}`)
})
