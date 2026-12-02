// Perf review 2026-12-02 #5: the live chat closes its subscription while the page is hidden and opens it again,
// from a little before it closed, when the page is shown.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { openChatFeed, REJOIN_SLACK_S } from "../src/readers/live-chat-feed.js"

const stream = { address: "30311:h:show" }
function fakePool(history = []) {
  const subs = []
  return { subs, querySync: async () => history, subscribeMany(relays, filter, { onevent }) { const s = { filter, onevent, closed: false, close() { this.closed = true } }; subs.push(s); return s } }
}
function fakeDoc() {
  const on = {}
  return { visibilityState: "visible", addEventListener: (k, f) => { on[k] = f }, removeEventListener: k => { delete on[k] }, on,
    set(v) { this.visibilityState = v; on.visibilitychange?.() } }
}
const tick = () => new Promise(r => setTimeout(r, 0))

test("history first, then live from now; each event once", async () => {
  const pool = fakePool([{ id: "a", created_at: 1 }]), doc = fakeDoc(), evs = new Map()
  let changes = 0
  openChatFeed({ pool, relays: ["wss://r"], stream, evs, changed: () => changes++, doc, now: () => 1000 })
  await tick()
  assert.equal(pool.subs.length, 1)
  assert.equal(pool.subs[0].filter.since, 1000)
  assert.deepEqual(pool.subs[0].filter["#a"], [stream.address])
  pool.subs[0].onevent({ id: "b" }); pool.subs[0].onevent({ id: "b" }); pool.subs[0].onevent({ id: "a" })
  assert.deepEqual([...evs.keys()], ["a", "b"])
  assert.equal(changes, 2, "the history, then b once")
})

test("hidden closes the subscription; shown opens it from a minute before it closed", async () => {
  const pool = fakePool(), doc = fakeDoc(), evs = new Map()
  let t = 1000
  const close = openChatFeed({ pool, relays: [], stream, evs, changed() {}, doc, now: () => t })
  await tick()
  t = 1100; doc.set("hidden")
  assert.equal(pool.subs[0].closed, true)
  doc.set("hidden")
  t = 5000; doc.set("visible")
  assert.equal(pool.subs.length, 2)
  assert.equal(pool.subs[1].filter.since, 1100 - REJOIN_SLACK_S)
  doc.set("visible")
  assert.equal(pool.subs.length, 2, "shown twice opens once")
  close()
  assert.equal(pool.subs[1].closed, true)
  assert.equal(doc.on.visibilitychange, undefined)
})

test("opened in a hidden page: nothing live until shown, then from when it was opened", async () => {
  const pool = fakePool(), doc = fakeDoc(), evs = new Map()
  doc.visibilityState = "hidden"
  let t = 1000
  openChatFeed({ pool, relays: [], stream, evs, changed() {}, doc, now: () => t })
  await tick()
  assert.equal(pool.subs.length, 0)
  t = 2000; doc.set("visible")
  assert.equal(pool.subs[0].filter.since, 1000 - REJOIN_SLACK_S)
})

test("closed before the history arrives: nothing opens; a failed ask says so once", async () => {
  const pool = fakePool(), doc = fakeDoc()
  openChatFeed({ pool, relays: [], stream, evs: new Map(), changed() {}, doc })()
  await tick()
  assert.equal(pool.subs.length, 0)
  let fails = 0
  openChatFeed({ pool: { ...pool, querySync: async () => { throw new Error("x") } }, relays: [], stream, evs: new Map(), changed() {}, onFail: () => fails++, doc })
  await tick()
  assert.equal(fails, 1)
})

test("the chat column uses it", () => {
  const src = readFileSync(new URL("../src/readers/LiveChat.jsx", import.meta.url), "utf8")
  assert.match(src, /openChatFeed\(\{ pool, relays: chatRelays\(s\), stream: s, evs, changed: redraw/)
  assert.doesNotMatch(src, /subscribeMany/)
})
