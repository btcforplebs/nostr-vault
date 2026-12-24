// A thread whose first post the relays didn't answer with: it is asked for again by itself, the feed card's copy stands
// in for it, and a post that is really gone ends with the message and "Try again" (components/ThreadRootMissing.jsx).
// Test keys only; no real relay is reached (pool.subscribeEose and querySync are stubbed).
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils" // Vite 8's own transformer
import { generateSecretKey, finalizeEvent, getPublicKey } from "nostr-tools/pure"
import { h, render } from "preact"
import { dialAgain } from "../src/net/thread.js"
import { roots } from "../src/net/feed-roots.js"
import { pool } from "../src/net/pool.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { ThreadScreen } = await import("../src/screens/ThreadScreen.jsx")
const { ROOT_ASKS_MS } = await import("../src/components/ThreadRootMissing.jsx")
const REAL_WAITS = [...ROOT_ASKS_MS]

// Just enough DOM for Preact, with clicks; and a window that hears "online".
class Node {
  onclick = null // Preact looks for it to name the event "click"
  constructor(type, name) { Object.assign(this, { nodeType: type, localName: name, nodeName: name, childNodes: [], attributes: {}, style: {}, parentNode: null, ev: {} }) }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes ?? []; return s[s.indexOf(this) + 1] ?? null }
  contains(n) { for (; n; n = n.parentNode) if (n === this) return true; return false }
  insertBefore(n, ref) {
    n.parentNode?.removeChild(n)
    const i = ref ? this.childNodes.indexOf(ref) : -1
    i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n)
    n.parentNode = this
    return n
  }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(type, f) { this.ev[type.toLowerCase()] = f }
  removeEventListener(type) { delete this.ev[type.toLowerCase()] }
  click() { this.ev.click.call(this, { type: "click", target: this, stopPropagation() {}, preventDefault() {} }) }
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  set textContent(v) { this.childNodes = []; if (v) this.appendChild(document.createTextNode(v)) }
}
globalThis.document = {
  createElement: name => new Node(1, name),
  createElementNS: (_, name) => new Node(1, name),
  createTextNode: data => Object.assign(new Node(3, "#text"), { data: String(data) }),
}
const windowEvents = new EventTarget()
globalThis.addEventListener = (...a) => windowEvents.addEventListener(...a)
globalThis.removeEventListener = (...a) => windowEvents.removeEventListener(...a)
Object.defineProperty(globalThis.navigator, "onLine", { value: true, configurable: true })

const now = Math.floor(Date.now() / 1000), author = generateSecretKey(), replier = generateSecretKey()
const root = finalizeEvent({ kind: 1, created_at: now - 600, tags: [], content: "the root note" }, author)
const reply = finalizeEvent({ kind: 1, created_at: now - 500, tags: [["e", root.id, "", "root"]], content: "the kept reply" }, replier)
const matches = (f, e) => (!f.ids || f.ids.includes(e.id)) && (!f.kinds || f.kinds.includes(e.kind)) &&
  (!f["#e"] || e.tags.some(t => t[0] === "e" && f["#e"].includes(t[1]))) && (!f.authors || f.authors.includes(e.pubkey))
const tick = ms => new Promise(r => setTimeout(r, ms))
const until = async (cond, what, ms = 3000) => { const end = Date.now() + ms; while (!cond()) { if (Date.now() > end) assert.fail(`timed out waiting for ${what}`); await tick(5) } }
const buttons = n => [...(n.localName === "button" ? [n] : []), ...n.childNodes.flatMap(buttons)]
const tryAgain = el => buttons(el).find(b => b.textContent === "Try again")
const NOT_FOUND = /The note this thread starts from wasn't found\./

/** Opens the reply's thread with only the reply in /feed, as the 8-day cleanup leaves it. `relay`: "down" fails every
 *  ask, "up" answers with the root, "empty" answers without it. `waits`: the thread's own asks, in ms. */
function open(t, { relay, waits, stored = [reply] }) {
  const state = { relay, rootAsks: 0 }
  const { subscribeEose, querySync } = pool
  pool.subscribeEose = (_, f, p) => {
    if (f.ids?.includes(root.id)) state.rootAsks++
    const now = state.relay
    queueMicrotask(() => {
      if (now === "up") for (const e of [root, reply]) if (matches(f, e)) p.onevent(e)
      p.onclose?.([now === "down" ? "connection failed" : "closed automatically on eose"])
    })
    return { close() {} }
  }
  pool.querySync = async () => []
  ROOT_ASKS_MS.splice(0, 9, ...waits)
  const vault = { feed: { query: async f => stored.filter(e => matches(f, e)), event: async ev => { stored.push(ev); return { ok: true } } } }
  const el = document.createElement("div")
  render(h(ThreadScreen, { ctx: { vault, account: { follows: [getPublicKey(replier)], relays: { read: ["wss://one.example"] } } }, id: reply.id }), el)
  const leave = () => render(null, el)
  t.after(() => { leave(); roots.clear(); ROOT_ASKS_MS.splice(0, 9, ...REAL_WAITS); Object.assign(pool, { subscribeEose, querySync }) })
  return { state, el, leave }
}
// DEFAULT_RELAYS are asked beside the reader's one relay: one ask of the thread is this many asks for the root.
const perAsk = async s => { await until(() => s.state.rootAsks > 0 && NOT_FOUND.test(s.el.textContent), "the first ask to miss"); return s.state.rootAsks }

test("the thread asks by itself after 5 s, then 30 s", () => assert.deepEqual(REAL_WAITS, [5_000, 30_000]))

test("relays that failed and then answer: the first post appears without opening the thread again", async t => {
  const s = open(t, { relay: "down", waits: [60, 60] })
  await perAsk(s)
  assert.ok(tryAgain(s.el), "Try again is under the message")
  s.state.relay = "up"
  await until(() => /the root note/.test(s.el.textContent), "the first post")
  assert.doesNotMatch(s.el.textContent, NOT_FOUND)
  assert.equal(tryAgain(s.el), undefined)
  const asks = s.state.rootAsks
  await tick(200)
  assert.equal(s.state.rootAsks, asks, "found: nothing more is asked")
})

test("a post that's really gone: two more asks, then only the message and the button, which asks once", async t => {
  const s = open(t, { relay: "empty", waits: [30, 60] })
  const one = await perAsk(s)
  await until(() => s.state.rootAsks === 3 * one, "both asks")
  await tick(300)
  assert.equal(s.state.rootAsks, 3 * one, "the asking stopped")
  assert.match(s.el.textContent, NOT_FOUND)
  assert.match(s.el.textContent, /the kept reply/)
  tryAgain(s.el).click()
  await until(() => s.state.rootAsks === 4 * one, "the button's ask")
  await until(() => tryAgain(s.el), "the button back")
  await tick(200)
  assert.equal(s.state.rootAsks, 4 * one, "one ask per tap")
})

test("Try again brings the first post", async t => {
  const s = open(t, { relay: "down", waits: [] })
  await perAsk(s)
  s.state.relay = "up"
  tryAgain(s.el).click()
  await until(() => /the root note/.test(s.el.textContent), "the first post")
})

test("a reconnect asks again, also after the thread's own asks are used up", async t => {
  const s = open(t, { relay: "down", waits: [] })
  await perAsk(s)
  s.state.relay = "up"
  windowEvents.dispatchEvent(new Event("online"))
  await until(() => /the root note/.test(s.el.textContent), "the first post")
})

test("leaving the thread stops the asking, reconnects included", async t => {
  const s = open(t, { relay: "down", waits: [60, 60] })
  const one = await perAsk(s)
  s.leave()
  windowEvents.dispatchEvent(new Event("online"))
  await tick(300)
  assert.equal(s.state.rootAsks, one)
})

test("the feed card's copy stands in for a first post nobody answers with", async t => {
  roots.set(root.id, { ev: root, at: 0 })
  const s = open(t, { relay: "down", waits: [30, 30] })
  await until(() => /the root note/.test(s.el.textContent), "the card's copy")
  const asks = s.state.rootAsks
  await tick(200)
  assert.equal(s.state.rootAsks, asks, "nothing is missing, so nothing more is asked")
  assert.doesNotMatch(s.el.textContent, NOT_FOUND)
})

test("a reply only the feed card has opens under its missing first post, which is still asked for", async t => {
  roots.set(reply.id, { ev: reply, at: 0 })
  const s = open(t, { relay: "down", waits: [60, 60], stored: [] })
  await perAsk(s)
  assert.match(s.el.textContent, /the kept reply/)
  s.state.relay = "up"
  await until(() => /the root note/.test(s.el.textContent), "the first post")
})

test("the opened reply landing after the ask gave up on it is never drawn as the thread's start", async t => {
  const s = open(t, { relay: "down", waits: [60, 400], stored: [] })
  await until(() => NOT_FOUND.test(s.el.textContent), "the first ask to miss") // the first post's id isn't known yet
  roots.set(reply.id, { ev: reply, at: 0 }) // the feed's own request for it, still running until now
  await until(() => /the kept reply/.test(s.el.textContent), "the reply")
  assert.match(s.el.textContent, NOT_FOUND, "its first post is still missing")
  s.state.relay = "up"
  await until(() => /the root note/.test(s.el.textContent), "the first post")
})

test("dialAgain ends a relay's rest but keeps its count of failures", () => {
  const k = "wss://rests.example/"
  pool.coolDowns.set(k, { n: 3, socket: true, until: Date.now() + 60_000 })
  dialAgain(["wss://rests.example", "not a url", "wss://never-failed.example"])
  assert.equal(pool.coolingDown(k), false)
  assert.equal(pool.coolDowns.get(k).n, 3, "one more failure rests it longer, not from the start")
  assert.equal(pool.coolDowns.size, 1)
  pool.coolDowns.clear()
})
