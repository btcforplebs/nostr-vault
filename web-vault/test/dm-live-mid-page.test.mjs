// A message that arrives live while a page of stored ones is still coming (before EOSE) can be dated two days back
// (NIP-59). Its date must not decide where the next page starts, or everything between is skipped (Tron, 2026-12-27).
import "./support/no-network.mjs"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { LivePool, pool } from "../src/net/pool.js"
import { getMessages, loadMessages, resetMessages } from "../src/net/dms.js"
import { nextUntil } from "../src/net/dm-page-end.js"
import { forgetOlder, loadOlder, olderState } from "../src/net/dm-older.js"
after(() => pool.destroy())

const ME = "a".repeat(64), THEM = "b".repeat(64), R = "wss://r.example", now = Math.floor(Date.now() / 1000), N = 2000
let n = 0
const ev = (kind, at, from = THEM, to = ME) => ({ id: (++n).toString(16).padStart(64, "0"), pubkey: from, kind, created_at: at, tags: [["p", to]], content: "x", sig: "c".repeat(128) })
const KINDS = { "gift wraps, your own copies among them": at => ev(1059, at), "kind 4 to you": at => ev(4, at), "kind 4 you sent": at => ev(4, at, ME, THEM) }
// The relay: 2,000 stored over 20 hours. `inject(page, place, size)` -> how many live ones go out before stored event `place`.
let stored = [], inject = () => 0, asks = 0, live = []
class Sock { static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
  constructor(url) { this.url = url; this.readyState = 0; setTimeout(() => { this.readyState = 1; this.onopen?.() }) }
  send(raw) { const [t, id, f] = JSON.parse(raw); if (t !== "REQ") return
    const hit = e => f.kinds.includes(e.kind) && (!f.authors || f.authors.includes(e.pubkey)) && (!f["#p"] || f["#p"].includes(e.tags[0][1])) && e.created_at >= (f.since ?? 0) && e.created_at <= (f.until ?? Infinity)
    setTimeout(() => { const page = stored.filter(hit).sort((a, b) => b.created_at - a.created_at).slice(0, Math.min(f.limit, 500)), nth = page.length ? ++asks : 0
      const send = e => this.onmessage?.({ data: JSON.stringify(["EVENT", id, e]) })
      for (let i = 0; i <= page.length; i++) { for (let k = nth ? inject(nth, i, page.length) : 0; k > 0; k--) { const e = live.pop(); if (e && hit(e)) { stored.push(e); send(e) } } if (page[i]) send(page[i]) }
      this.onmessage?.({ data: JSON.stringify(["EOSE", id]) }) }) }
  close() { if (this.readyState >= 2) return; this.readyState = 3; setTimeout(() => this.onclose?.({})) } }

function browser(make, count = 1) {
  resetMessages(ME); forgetOlder(); asks = 0; inject = () => 0
  stored = Array.from({ length: N }, (_, i) => make(now - i * 36)); live = Array.from({ length: count }, (_, i) => make(now - 2 * 86400 + i))
  const got = new Set(), net = new LivePool({ websocketImplementation: Sock, verifyEvent: () => true })
  const crypto = { decrypt: async () => "{}", decrypt04: async () => "hello" }, chat = { event: async e => { got.add(e.id); return { ok: true } }, query: async () => [] }
  const ctx = { vault: {}, session: { method: "local", pubkey: ME }, signer: {} }, s = { t: now * 1000 }
  s.load = () => loadMessages(ctx, [R], { net, crypto, chat, cache: false, wait: 3000, clock: () => s.t })
  s.older = () => loadOlder(ctx, [R], { net, crypto, chat })
  // Of all the relay holds, the live one too: neither opened nor waiting behind Open more.
  s.missing = () => stored.filter(e => !got.has(e.id) && !getMessages().messages.has(e.id)).length - (stored[0].kind === 4 ? getMessages().more : 0)
  s.done = () => net.destroy()
  return s
}
// Where on the page the live one lands: among the stored ones, just before the last, or after it.
const PLACES = { "mid-page": size => size >> 1, "before the last": size => size - 1, "right before EOSE": size => size }

test("a page's end: its own order counts, not what came live; it always moves back", () => {
  const at = dates => dates.map(created_at => ({ created_at })), down = (from, n, by = 1) => Array.from({ length: n }, (_, i) => from - i * by)
  assert.equal(nextUntil(at(down(100, 10))), 91, "a short page: its last"); assert.equal(nextUntil([], 7), 7); assert.equal(nextUntil([]), null)
  assert.equal(nextUntil(at([100, 99, 5, 98, 200, 97])), 97, "one older and one newer in between")
  const full = down(5000, 500); assert.equal(nextUntil(at(full)), 4551)
  assert.ok(nextUntil(at([...full, ...down(90, 40)])) >= 4501, "forty right before EOSE")
  assert.ok(nextUntil(at(full.flatMap((d, i) => (i % 2 ? [d, i] : [d])))) >= 4501, "a flood of old ones all through it")
  assert.ok(nextUntil(at(full.toReversed())) >= 4501, "a relay that sends oldest first")
  assert.equal(nextUntil(at([...Array(60).fill(50)]), 50), 49, "a page of one second"); assert.equal(nextUntil(at([...Array(60).fill(50), 3]), 50), 49)
  assert.equal(nextUntil(at([...Array(58).fill(50), 49, 48]), 50), 49, "less than the overlap is older")
})

for (const [what, make] of Object.entries(KINDS)) test(`no live one: all ${what}, and the end is seen`, async () => {
  const s = browser(make); await s.load(); await s.older(); assert.equal(s.missing(), 0); assert.equal(olderState(ME).done, true); s.done()
})

test("forty live ones on one page, right before EOSE or all through it", async () => {
  for (const spread of [false, true]) {
    let k = 0
    const w = browser(at => ev(1059, at), 40); inject = (nth, i, size) => (nth !== 1 ? 0 : spread ? (i % 10 === 5 && k++ < 40 ? 1 : 0) : i === size ? 40 : 0)
    await w.load(); await w.older(); assert.equal(w.missing(), 0, String(spread)); w.done()
  }
})

for (const [what, make] of Object.entries(KINDS)) for (const page of [1, 2]) test(`scrolling up, ${what}: one live on page ${page}`, async () => {
  for (const [where, at] of Object.entries(PLACES)) {
    const s = browser(make); inject = (nth, i, size) => (nth === page && i === at(size) ? 1 : 0)
    await s.load(); await s.older()
    assert.equal(s.missing(), 0, where); assert.equal(olderState(ME).done, true); s.done()
  }
})

for (const [what, make] of Object.entries(KINDS)) for (const page of [1, 2]) test(`back after a week, ${what}: one live on page ${page}`, async () => {
  for (const [where, at] of Object.entries(PLACES)) {
    const s = browser(make), later = stored; stored = [make(now - 7 * 86400)]; s.t -= 6 * 86400_000
    await s.load(); stored = [...stored, ...later]; s.t += 6 * 86400_000; asks = 0; inject = (nth, i, size) => (nth === page && i === at(size) ? 1 : 0)
    await s.load(); assert.equal(s.missing(), 0, where); s.done()
  }
})
