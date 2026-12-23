// The profile lists on real relays (127.0.0.1 only), through the real pool and useNoteStream: the cases of the 12-23
// parity check, section 2, where the web skipped years. A person posts once a day for a year and a half; whatever a relay
// does, no draw may skip a day (net/person-pages.js). Throwaway keys.
import test, { after, describe } from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"
import { WebSocketServer } from "ws"
import { createServer } from "vite"
import { h, render } from "preact"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"

// Just enough DOM for preact (as profile-paging.test.mjs).
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {}; this.listeners = {} }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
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
  addEventListener(type, fn) { this.listeners[type] = fn }
  removeEventListener(type) { delete this.listeners[type] }
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
}
globalThis.document = {
  createElement: name => new Node(1, name),
  createElementNS: (_, name) => new Node(1, name),
  createTextNode: data => Object.assign(new Node(3, "#text"), { data: String(data) }),
}
const nodes = (n, out = []) => { out.push(n); n.childNodes.forEach(c => nodes(c, out)); return out }

const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
const load = p => vite.ssrLoadModule(p)
const { ProfileTabs, useNoteStream, QUIET_WAIT_MS } = await load("/src/screens/ProfileTabs.jsx")
const P = await load("/src/net/person.js"), { askPage, pageState } = await load("/src/net/person-pages.js")
const { setDirectoryReadRelays } = await load("/src/net/relay-directory.js"), { pool, verifierReady } = await load("/src/net/pool.js")

pool.idleTimeout = 1000 // else a closed socket's 90 s idle timer keeps the test process up

// Nothing may leave this machine.
const RealWS = globalThis.WebSocket, outside = []
pool._WebSocket = globalThis.WebSocket = class extends RealWS {
  constructor(u, ...a) { if (!/^ws:\/\/127\.0\.0\.1/.test(u)) { outside.push(u); throw new Error(`blocked ${u}`) } super(u, ...a) }
}

const D = 86_400, NOW = Math.floor(Date.now() / 1000) - 600
const tick = ms => new Promise(r => setTimeout(r, ms))
const servers = []
// `mode(n)` for its nth ask: "ok" | "hang" | "closed" | "drop" (half the page, then the socket goes). At most `cap` a page.
async function relay(evs, { mode = () => "ok", cap = 500, delay = 0 } = {}) {
  const s = new WebSocketServer({ host: "127.0.0.1", port: 0 })
  await new Promise(r => s.on("listening", r))
  servers.push(s)
  const r = { url: `ws://127.0.0.1:${s.address().port}`, asks: 0 }
  s.on("connection", w => w.on("message", m => {
    const [t, id, f] = JSON.parse(m)
    if (t !== "REQ") return
    const what = mode(r.asks++)
    if (what === "hang") return
    if (what === "closed") return w.send(JSON.stringify(["CLOSED", id, "rate-limited: slow down"]))
    setTimeout(() => {
      const hit = evs.filter(e => (!f.authors || f.authors.includes(e.pubkey)) && f.kinds.includes(e.kind) && (!f["#p"] || e.tags.some(g => g[0] === "p" && f["#p"].includes(g[1]))) && (f.until == null || e.created_at <= f.until) && (f.since == null || e.created_at >= f.since)).slice(0, Math.min(cap, f.limit ?? 500))
      for (const e of what === "drop" ? hit.slice(0, hit.length / 2) : hit) w.send(JSON.stringify(["EVENT", id, e]))
      if (what === "drop") return setTimeout(() => w.terminate(), 20)
      w.send(JSON.stringify(["EOSE", id]))
    }, delay)
  }))
  return r
}
const empty = await relay([])
P.setPeopleStore({ async get() { return null }, async put() {} })
setDirectoryReadRelays([empty.url])
after(async () => { pool.destroy(); for (const s of servers) { for (const c of s.clients) c.terminate(); s.close() } await vite.close(); assert.deepEqual(outside, []) })

// Someone with a note a day for a year and a half; each test has its own.
function someone() {
  const sk = generateSecretKey(), pk = getPublicKey(sk), other = generateSecretKey()
  const day = i => finalizeEvent({ kind: 1, created_at: NOW - i * D, tags: [], content: `day ${i}` }, sk)
  const mention = i => finalizeEvent({ kind: 1, created_at: NOW - i * D, tags: [["p", pk]], content: `day ${i}` }, other)
  const range = (f, from, to) => Array.from({ length: to - from }, (_, i) => f(from + i))
  return { pk, days: (from, to) => range(day, from, to), mentions: (from, to) => range(mention, from, to) }
}
// Signed before the tests start: thousands of signatures in between would hold up every page's clock.
const people = Array.from({ length: 12 }, (_, i) => {
  const w = someone(), days = i === 5 ? [] : w.days(0, 500), mentions = i === 5 ? w.mentions(0, 500) : []
  return { pk: w.pk, days: (a, b) => days.slice(a, b), mentions: (a, b) => mentions.slice(a, b) }
})
await verifierReady
const route = held => { const m = new Map(held.map(e => [e.id, e])); return {
  async query(f) { return [...m.values()].filter(e => f.kinds.includes(e.kind) && f.authors.includes(e.pubkey) && (!f.until || e.created_at <= f.until)).sort((a, b) => b.created_at - a.created_at).slice(0, f.limit) },
  async event(e) { m.set(e.id, e); return { ok: true } },
} }
const skips = l => l.findIndex((e, i) => i > 0 && l[i - 1].created_at - e.created_at > D)

// Opens the list, then loads `pages` pages as scrolling does, by hand where it says nobody answered.
async function scroll(open, older, pages) {
  const el = document.createElement("div"), out = {}, draws = [], log = []
  const Screen = () => { const s = out.s = useNoteStream(open, older, []); if (s.items.length && draws.at(-1) !== s.items) draws.push(s.items); return null }
  render(h(Screen), el)
  for (let i = 0; i < 400 && (!out.s || out.s.opening); i++) await tick(50)
  await tick(30)
  const note = () => log.push({ n: out.s.items.length, silent: out.s.silent, more: out.s.hasMore })
  note()
  for (let i = 0; i < pages && out.s.hasMore; i++) { const t = Date.now(); await out.s.loadOlder(out.s.silent ? {} : undefined); await tick(30); note(); log.at(-1).ms = Date.now() - t }
  render(null, el)
  for (const d of draws) assert.equal(skips(d), -1, `a draw of ${d.length} skips days after note ${skips(d)}`)
  return log
}
const person = (pk, relays, saved, pages) => {
  const book = P.personBook(pk), vault = { feed: route(saved) }, lists = Promise.resolve({ relays: { read: [], write: relays.map(r => r.url) }, contacts: undefined, found: true })
  return scroll(async show => pageState(book, await P.openPersonNotes(vault, pk, lists, { show, cursors: book, limit: 300 })), async () => pageState(book, await P.olderPersonNotes(vault, pk, book)), pages)
}
const own = (pk, relays, saved, pages) => {
  const book = P.ownBook(pk), vault = { outbox: route(saved) }
  return scroll(async show => pageState(book, await P.openOwnNotes(vault, pk, relays.map(r => r.url), { show, book })), async () => pageState(book, await P.ownOlder(vault, pk, { book })), pages)
}
const DEAD = { url: "ws://127.0.0.1:9" }
const fourth = what => ({ mode: n => (n === 3 ? what : "ok") })

describe("no draw skips a day", { concurrency: 4 }, () => {
  test("someone else, healthy relays, 200 old notes saved: not while it opens either", async () => {
    const w = people[0], log = await person(w.pk, [await relay(w.days(0, 500), { delay: 300 }), await relay(w.days(40, 45), { delay: 50 })], w.days(300, 480), 3)
    assert.ok(log.at(-1).n > log[0].n && log[0].n >= 50, JSON.stringify(log))
  })
  test("one relay holds only old notes", async () => {
    const w = people[1], log = await person(w.pk, [await relay(w.days(0, 500)), await relay(w.days(440, 490))], [], 4)
    assert.ok(log.at(-1).n >= 200)
  })
  for (const what of ["closed", "drop"]) test(`a relay's older page is ${what === "closed" ? "refused" : "cut off by a dropped socket"}, old notes saved`, async () => {
    const w = people[what === "closed" ? 2 : 11], log = await person(w.pk, [await relay(w.days(0, 500), fourth(what))], w.days(440, 480), 4)
    assert.ok(log.at(-1).n >= 200, JSON.stringify(log))
  })
  test("a relay's older page gets no answer in time, old notes saved", async () => {
    const w = people[3], log = await person(w.pk, [await relay(w.days(0, 500), fourth("hang"))], w.days(440, 480), 3)
    assert.ok(log.at(-1).n >= 200, JSON.stringify(log))
  })
  test("a refused page with nothing saved, while another relay has old notes", async () => {
    const w = people[4], log = await person(w.pk, [await relay(w.days(0, 500), fourth("closed")), await relay(w.days(440, 490))], [], 4)
    assert.ok(log.at(-1).n >= 200, JSON.stringify(log))
    assert.ok(log.some(l => l.ms > QUIET_WAIT_MS - 500), "the automatic page after it waited")
  })
  test("Tagged: one relay has only old mentions", async () => {
    const w = people[5], book = P.taggedBook(w.pk), urls = [(await relay(w.mentions(0, 500))).url, (await relay(w.mentions(440, 490))).url]
    const log = await scroll(async show => pageState(book, await P.openTagged(w.pk, urls, { show, book })), async () => pageState(book, await P.olderTagged(w.pk, { book })), 4)
    assert.ok(log.at(-1).n >= 200)
  })
  test("your own: the relay refuses older pages, old notes in the vault", async () => {
    const w = people[6], log = await own(w.pk, [await relay(w.days(0, 500), { mode: n => (n ? "closed" : "ok") })], w.days(440, 480), 2)
    assert.ok(log.every(l => l.n === 300 && l.more) && log.at(-1).silent, "it stops and says nobody answered")
  })
  test("your own: a relay that sends at most 100 a page, old notes in the vault", async () => {
    const w = people[7], log = await own(w.pk, [await relay(w.days(0, 500), { cap: 100 })], w.days(440, 480), 20)
    assert.equal(log.at(-1).n > 480, true)
  })
  test("a dead relay beside a good one doesn't freeze the list", async () => {
    const w = people[8], log = await person(w.pk, [await relay(w.days(0, 120)), DEAD], w.days(100, 120), 6)
    assert.deepEqual([log.at(-1).n, log.at(-1).more], [120, false])
  })
})

test("askPage: how a page ended, one dial past a cool-down, and offline is not a miss", async () => {
  const w = people[9], f = { kinds: [1], authors: [w.pk], limit: 10 }
  const good = await relay(w.days(0, 20)), key = u => `${u}/`
  const ask = async (r, o) => { const a = await askPage(r.url, f, o); return [a.events.length, a.ended] }
  pool.coolDowns.set(key(good.url), { n: 2, until: Date.now() + 60_000 })
  assert.deepEqual(await ask(good), [10, "answered"])
  assert.deepEqual(await ask(await relay(w.days(0, 20), { mode: () => "closed" })), [0, "missed"])
  assert.deepEqual(await ask(await relay(w.days(0, 20), { mode: () => "drop" })), [5, "missed"])
  assert.deepEqual(await ask(await relay(w.days(0, 20), { mode: () => "hang" }), { maxWait: 200 }), [0, "missed"])
  const cool = { n: 2, until: Date.now() + 60_000 }
  pool.coolDowns.set(key(DEAD.url), cool)
  assert.deepEqual(await ask(DEAD), [0, "missed"])
  assert.deepEqual(pool.coolDowns.get(key(DEAD.url)), cool, "for everyone else its cool-down is what it was")
  assert.deepEqual(await ask({ url: "wss://nos.lol" }), [0, "barred"])
  pool.setNeverConnect(["wss://blocked.example"])
  assert.deepEqual(await ask({ url: "wss://blocked.example" }), [0, "barred"])
  pool.setNeverConnect([])
  const { isOffline } = pool
  pool.isOffline = () => true
  try { assert.deepEqual(await ask(good), [0, "unsent"]) } finally { pool.isOffline = isOffline }
})

test("nobody answers: the profile says so and offers Try again, which goes on at once", async () => {
  const w = people[10], all = w.days(0, 60), el = document.createElement("div"), out = {}
  let down = true
  const r = await relay(all, { mode: () => (down ? "closed" : "ok") }), book = P.ownBook(w.pk), vault = { outbox: route([]) }
  const Screen = () => {
    const notes = out.notes = useNoteStream(async show => pageState(book, await P.openOwnNotes(vault, w.pk, [r.url], { show, book, limit: 5 })), async () => pageState(book, await P.ownOlder(vault, w.pk, { book })), [])
    const tagged = useNoteStream(async () => [], async () => [], [])
    return h(ProfileTabs, { notes: { ...notes, items: [] }, tagged, articles: [], pubkey: w.pk, blocked: new Set() })
  }
  render(h(Screen), el)
  for (let i = 0; i < 100 && !/Try again/.test(el.textContent); i++) await tick(20)
  assert.match(el.textContent, /No relay answered, so more posts can't load\./)
  const asked = r.asks
  await tick(300)
  assert.equal(r.asks, asked, "nothing goes on by itself")
  down = false
  const b = nodes(el).find(n => n.localName === "button" && n.textContent === "Try again"), t0 = Date.now()
  b.listeners.Click.call(b, { type: "Click", currentTarget: b, target: b })
  for (let i = 0; i < 100 && !out.notes.items.length; i++) await tick(20)
  assert.ok(out.notes.items.length > 0 && Date.now() - t0 < 2000, `${out.notes.items.length} after ${Date.now() - t0} ms, asked ${r.asks}`)
  assert.equal(out.notes.silent, false)
  render(null, el)
})
