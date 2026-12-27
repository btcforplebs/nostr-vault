// One empty answer doesn't end a feed (parity review 2026-12-27, Web 3; iPhone and Mac #4273): an empty Older page is
// asked for again, and no answer at all is a failure with Try again. The rule, then the real Feed on relays that go
// quiet and come back. Nothing reaches the network.
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { feedEnd, countedQuery, EMPTY_WAIT_MS, MAX_EMPTY_PAGES } from "../src/net/feed-end.js"
import { pool } from "../src/net/pool.js"

test("the end is three empty pages in a row; a page with notes starts the count over", () => {
  const e = feedEnd(), empty = { added: 0, asked: 2, failed: 0 }
  assert.equal(MAX_EMPTY_PAGES, 3)
  const one = e.page(empty), two = e.page({ ...empty, failed: 1 })
  assert.deepEqual([one.state, two.state], ["", ""]); assert.ok(one.wait > 0 && two.wait > one.wait)
  assert.deepEqual(e.page({ added: 5, asked: 2, failed: 1 }), { state: "", wait: 0 })
  assert.deepEqual([e.page(empty).state, e.page(empty).state, e.page(empty).state], ["", "", "end"])
  assert.equal(feedEnd().page({ added: 0, asked: 0 }).state, "end", "every relay already said it has nothing older")
})

test("no answer at all is a failure, never the end", () => {
  const e = feedEnd()
  for (let i = 0; i < 5; i++) assert.throws(() => e.page({ added: 0, asked: 2, failed: 2 }), /no relay answered/)
  assert.equal(e.page({ added: 0, asked: 2, failed: 0 }).state, "")
})

test("an Older page counts the relays that didn't answer, keeps what they sent, and shows each note once", async () => {
  const c = countedQuery(async (url, f) => {
    if (url === "wss://down") throw Object.assign(new Error("down"), { events: [{ id: "b" }] })
    return f.until ? [{ id: "a" }, { id: "b" }] : []
  })
  assert.deepEqual((await c.query(["wss://up", "wss://down"], { until: 5 }, {})).map(e => e.id).sort(), ["a", "b"])
  await c.query(["wss://down"], { kinds: [3] }, {}) // a lookup on the side is no page
  assert.deepEqual([c.asked, c.failed], [2, 1])
})

// The waits between empty pages, 20 times shorter here.
const realTimeout = globalThis.setTimeout
globalThis.setTimeout = (f, ms, ...a) => realTimeout(f, ms === EMPTY_WAIT_MS || ms === 2 * EMPTY_WAIT_MS ? ms / 20 : ms, ...a)

// The Feed. Older is always in view, so it loads by itself.
const hex = n => n.toString(16).padStart(64, "0"), me = hex(1), friend = hex(2), now = Math.floor(Date.now() / 1000)
const NOTES = Array.from({ length: 330 }, (_, i) => ({ id: hex(0xbee000 + i), pubkey: friend, kind: 1, created_at: now - 60 - i * 30, tags: [["t", "bench"]], content: `note ${i}`, sig: "" }))
const store = new Map(), heard = new Map()
globalThis.localStorage = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, String(v)), removeItem: k => store.delete(k) }
globalThis.addEventListener = (t, f) => heard.set(t, [...(heard.get(t) ?? []), f])
globalThis.removeEventListener = (t, f) => heard.set(t, (heard.get(t) ?? []).filter(x => x !== f))
globalThis.IntersectionObserver = class { constructor(f) { this.f = f } observe() { this.t = setTimeout(() => this.f([{ isIntersecting: true }])) } disconnect() { clearTimeout(this.t) } }
globalThis.document.scrollingElement = { scrollHeight: 100, scrollTop: 0 } // near the bottom, so every note read is drawn
let online = true
Object.defineProperty(globalThis.navigator, "onLine", { get: () => online, configurable: true })
let how = "fine", older = 0, began = 0 // "fine" | "empty": the first page, every relay says it has nothing | "down": none answers
pool.ensureRelay = async () => ({})
pool.subscribeMany = () => ({ close() {} }); pool.subscribeMap = () => ({ close() {} })
pool.subscribeEose = (urls, f, params) => {
  if (f.until && !older++) began = Date.now()
  const mode = !f.until || (how === "empty" && Date.now() - began > 50) ? "fine" : how
  setTimeout(() => {
    if (mode === "fine" && f.kinds?.includes(1)) for (const e of NOTES.filter(e => (!f.until || e.created_at <= f.until) && (!f.authors || f.authors.includes(e.pubkey))).slice(0, f.limit)) params.onevent?.(e)
    params.onclose?.(urls.map(url => ({ url, reason: mode === "down" ? "connection failed" : "closed automatically on eose" })))
  })
  return { close() {} }
}
const { FeedScreen } = await import("../src/screens/FeedScreen.jsx")
const ctx = { vault: { feed: { event: async () => ({ ok: true }), query: async () => [] } }, session: { pubkey: me },
  account: { follows: [friend, ...[3, 4, 5, 6, 7].map(hex)], relays: { read: ["wss://one.example", "wss://two.example"], write: [] }, loaded: true } }
const until = async (what, why, ms = 8000) => { for (const t = Date.now(); Date.now() - t < ms;) { if (what()) return; await settle(1) } assert.fail(typeof why === "function" ? why() : why) }
/** The Feed on `choice`, its relays answering `mode` once the first page is there. */
async function feed(choice, mode) {
  store.clear(); store.set("nv-feed", JSON.stringify(choice)); how = "fine"; older = 0; online = true
  how = mode
  const c = await draw(FeedScreen, { ctx })
  await until(() => older > 0, "Older never asked")
  return c
}
const oldest = c => /note 329/.test(c.text())
const ended = c => /No older notes/.test(c.text())

for (const choice of [{ mode: "global", tag: "" }, { mode: "hashtag", tag: "bench" }]) {
  test(`${choice.mode}: relays that say "nothing" for a moment don't end it`, async () => {
    const c = await feed(choice, "empty")
    await until(() => ended(c), () => `it never got to its end: ${older} asks, ${c.text().slice(-200)}`)
    assert.ok(oldest(c), `one empty answer ended the feed: ${older} asks, ${c.text().slice(-120)}`)
    c.unmount()
  })
}

test("no relay answers, or the browser is offline: it says so and offers Try again, and back online it goes on", async () => {
  const c = await feed({ mode: "global", tag: "" }, "down")
  await until(() => /Couldn't load older notes \(no relay answered\)/.test(c.text()), "no line about it")
  const asked = older
  await settle(20)
  assert.equal(older, asked, "it doesn't ask over and over")
  assert.equal(ended(c), false)
  online = false
  await c.press("Try again")
  await until(() => /Couldn't load older notes \(you're offline\)/.test(c.text()), "offline isn't said")
  assert.equal(older, asked)
  online = true; how = "fine"
  for (const f of heard.get("online") ?? []) f()
  await until(() => older > asked, "back online, it never asked again")
  c.unmount()
})
