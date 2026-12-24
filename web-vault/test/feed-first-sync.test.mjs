// The Following feed's first sync: notes show as each chunk of follows lands, not only after the last one, and the
// screen never says "Up to date" before the follow list is known. Renders FeedScreen (through Vite's SSR loader, for
// the JSX) into a small fake DOM, with a fake vault and fake relays.
import test from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { h, render } from "preact"
import { eoseFromQuerySync } from "./support/eose-from-query.mjs"

// Just enough DOM for preact to render into and for the test to read text back.
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {} }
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
  addEventListener(type, fn) { (this.on ??= {})[type] = fn } // kept, so a test can click
  removeEventListener() {}
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  set textContent(v) { this.childNodes = []; if (v) this.appendChild(document.createTextNode(v)) }
}
globalThis.document = {
  createElement: name => new Node(1, name),
  createElementNS: (_, name) => new Node(1, name),
  createTextNode: data => Object.assign(new Node(3, "#text"), { data: String(data) }),
}

const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
const { FeedScreen } = await vite.ssrLoadModule("/src/screens/FeedScreen.jsx")
const { pool, DEFAULT_RELAYS } = await vite.ssrLoadModule("/src/net/pool.js")
eoseFromQuerySync(pool) // the Following sync reads relays through relay-ask.js
const R = DEFAULT_RELAYS.length // an account with no read list reads from the defaults
test.after(() => vite.close())

Object.defineProperty(globalThis.navigator, "onLine", { value: true, configurable: true })
const tick = (ms = 0) => new Promise(r => setTimeout(r, ms))
const hex = (n, w = 64) => n.toString(16).padStart(w, "0")
const follows = Array.from({ length: 300 }, (_, i) => hex(i + 1)) // three groups of FEED_AUTHORS_PER_REQ (100)
const now = Math.floor(Date.now() / 1000)

/** Haven /feed in memory. */
function fakeVault() {
  const evs = []
  const feed = {
    async event(ev) { if (evs.some(e => e.id === ev.id)) return { ok: false, message: "duplicate:" }; evs.push(ev); return { ok: true } },
    async query(f) {
      return evs.filter(e => f.kinds.includes(e.kind) && f.authors.includes(e.pubkey) && (!f.until || e.created_at <= f.until))
        .sort((a, b) => b.created_at - a.created_at).slice(0, f.limit)
    },
  }
  return { feed, outbox: feed }
}

/** Relays that answer each chunk of authors only when the test lets them. */
function gatedRelays() {
  const gates = []
  pool.ensureRelay = async () => ({})
  pool.querySync = async (_, f) => !f.kinds.includes(1) ? [] : new Promise(resolve => gates.push(() => resolve(f.authors.slice(0, 3).map((pk, i) => ({ id: hex(parseInt(pk, 16) * 10 + i), pubkey: pk, kind: 1, created_at: now - i, tags: [], content: `note from ${pk.slice(-3)}`, sig: "" })))))
  // The live subscription for new notes (net/feed-live.js): recorded, never opened.
  const live = []
  pool.subscribeMany = (urls, filter, params) => { const sub = { filter, params, closed: false, close() { sub.closed = true } }; live.push(sub); return sub }
  // Following's live REQ carries several filters per relay (feed-live.js subscribeAll): one fake sub per filter here.
  pool.subscribeMap = (reqs, params) => { const subs = [...new Set(reqs.map(r => r.filter))].map(f => pool.subscribeMany([...new Set(reqs.map(r => r.url))], f, params)); return { close() { subs.forEach(s => s.close()) } } }
  // Each relay is asked on its own: a chunk is one gate per relay (R here, the default relays).
  return { live, pending: () => gates.length, release: () => gates.shift()(), releaseChunk: () => { for (const g of gates.splice(0)) g() } }
}

function mount(account) {
  const el = document.createElement("div")
  const ctx = { vault: fakeVault(), account }
  render(h(FeedScreen, { ctx }), el)
  return { el, ctx, rerender: account => { ctx.account = account; render(h(FeedScreen, { ctx: { ...ctx, account } }), el) } }
}
const text = el => el.textContent
const until = async (cond, what) => { for (let i = 0; i < 200; i++) { if (cond()) return; await tick(5) } assert.fail(`timed out waiting for ${what}`) }

test("before the follow list arrives the feed doesn't claim to be up to date", async () => {
  gatedRelays()
  const { el } = mount({ follows: [], relays: { read: [] }, loaded: false })
  await tick(50)
  assert.match(text(el), /Loading your follows…/)
  assert.doesNotMatch(text(el), /Up to date/)
  render(null, el)
})

test("the first chunk of follows is asked alone and its notes show; the other chunks are then asked together", async () => {
  const relays = gatedRelays()
  const m = mount({ follows: [], relays: { read: [] }, loaded: false })
  await tick(20)
  m.rerender({ follows, relays: { read: [] }, loaded: true })
  await until(() => relays.pending() === R, "chunk 1 asked of every default relay")
  await tick(20)
  assert.equal(relays.pending(), R, "later chunks asked before the first screen's chunk landed")
  assert.match(text(m.el), /Fetching notes from the people you follow…/)
  assert.doesNotMatch(text(m.el), /No notes saved yet\./)

  relays.releaseChunk() // chunk 1 of 3 (follows 1-100) lands
  await until(() => /note from/.test(text(m.el)), "chunk 1's notes on screen")
  // 300 follows: chunks 2 and 3 open together, not one after the other.
  await until(() => relays.pending() === 2 * R, "chunks 2 and 3 asked together")
  assert.match(text(m.el), /Syncing 100\/300 follows · 3 saved/)
  assert.doesNotMatch(text(m.el), /No notes saved yet\./)

  relays.releaseChunk()
  await until(() => /9 notes saved to your vault/.test(text(m.el)), "the finished sync")
  assert.equal((text(m.el).match(/note from/g) ?? []).length, 9, "a note both relays sent is saved once")
  render(null, m.el)
})

test("the first relay's notes show while a slower relay is still answering", async () => {
  const relays = gatedRelays()
  const m = mount({ follows: [], relays: { read: [] }, loaded: false })
  await tick(20)
  m.rerender({ follows, relays: { read: [] }, loaded: true })
  await until(() => relays.pending() === R, "every default relay asked for chunk 1")
  relays.release() // the fast relay answers; the slow ones haven't
  await until(() => /note from/.test(text(m.el)), "the fast relay's notes on screen")
  // The slow relays are still being waited on for chunk 1; the fast one is asked for chunks 2 and 3 meanwhile, and a
  // relay that hasn't answered yet isn't asked for more.
  await until(() => relays.pending() === R - 1 + 2, "chunks 2 and 3 asked of the fast relay alone")
  assert.match(text(m.el), /Syncing 100\/300 follows · 3 saved/)
  for (let i = 1; i < R; i++) relays.release() // the slow relays' chunk 1
  await until(() => relays.pending() === 2 * R, "chunks 2 and 3 asked of every relay")
  assert.equal((text(m.el).match(/note from/g) ?? []).length, 3, "the slow relay's copies aren't saved twice")
  relays.releaseChunk()
  await until(() => /notes saved to your vault/.test(text(m.el)), "the finished sync")
  render(null, m.el)
})

test("answers landing while the feed is being read wait for one more read, not one read each", async () => {
  const relays = gatedRelays()
  // Its four relays, each with notes of its own: every answer saves something. The defaults aren't added on top of
  // a read list any more (outbox model W-O1: the follows' own outboxes are asked instead).
  const gated = pool.querySync
  let n = 1000
  pool.querySync = async (urls, f, o) => (await gated(urls, f, o)).map(e => ({ ...e, id: hex(n++) }))
  const own = ["wss://c", "wss://d", "wss://e", "wss://f"]
  const m = mount({ follows: [], relays: { read: [] }, loaded: false })
  // A read of every follow takes a while in Haven; count the reads of more than one note.
  const query = m.ctx.vault.feed.query.bind(m.ctx.vault.feed)
  let reads = 0
  m.ctx.vault.feed.query = async f => { if (f.limit > 1) reads++; await tick(30); return query(f) }
  await tick(20)
  m.rerender({ follows, relays: { read: own }, loaded: true })
  const N = own.length
  await until(() => relays.pending() === N, "chunk 1 asked of every relay")
  relays.releaseChunk()
  await until(() => relays.pending() === 2 * N, "chunks 2 and 3 asked")
  await until(() => /Syncing 100\/300/.test(text(m.el)), "chunk 1 shown")
  await tick(100)
  const before = reads
  relays.releaseChunk() // 2N answers, each saving notes, all inside one read
  await until(() => new RegExp(`${9 * N} notes saved to your vault`).test(text(m.el)), "the finished sync")
  assert.ok(reads - before <= 3, `${reads - before} reads for ${2 * N} answers`)
  render(null, m.el)
})

test("two syncs at once (Refresh during the background tick) don't fail on a note both are writing", async () => {
  const { syncFeed } = await vite.ssrLoadModule("/src/net/sync.js")
  pool.ensureRelay = async () => ({})
  const evs = Array.from({ length: 150 }, (_, i) => ({ id: hex(i + 1), pubkey: follows[0], kind: 1, created_at: now - i, tags: [], content: "", sig: "" }))
  pool.querySync = async () => evs
  // Haven's client: one request per id at a time, answered on a later tick.
  const busy = new Set(), saved = new Set()
  const feed = {
    event: ev => busy.has(ev.id) ? Promise.reject(new Error(`request ${ev.id} already in flight`))
      : (busy.add(ev.id), tick(1).then(() => { busy.delete(ev.id); const ok = !saved.has(ev.id); saved.add(ev.id); return { ok, message: ok ? "" : "duplicate:" } })),
    query: async () => [],
  }
  const vault = { feed }
  const [a, b] = await Promise.all([syncFeed(vault, follows.slice(0, 3), ["wss://a", "wss://b"]), syncFeed(vault, follows.slice(0, 3), ["wss://a", "wss://b"])])
  assert.equal(a + b, 150, "every note saved once, neither sync failed")
})

test("a follow's new note arrives live, is saved and goes in on its own (no pill); leaving the Feed closes the subscription", async () => {
  const relays = gatedRelays()
  const m = mount({ follows: [], relays: { read: [] }, loaded: false })
  await tick(20)
  m.rerender({ follows, relays: { read: [] }, loaded: true })
  // Just enough of a window for this DOM (the Feed reads how far it is scrolled).
  const window = { addEventListener() {}, removeEventListener() {}, scrollY: 0 }
  Object.assign(globalThis, window)
  await until(() => relays.pending() === R, "chunk 1 asked")
  relays.releaseChunk()
  await until(() => relays.pending() === 2 * R, "chunks 2 and 3 asked")
  relays.releaseChunk()
  await until(() => /notes saved to your vault/.test(text(m.el)), "the finished sync")
  // One REQ per 100 follows, from now on, for the feed's kinds.
  const open = relays.live.filter(s => !s.closed)
  assert.deepEqual(open.map(s => s.filter.authors.length), [100, 100, 100])
  // Opened `LIVE_SINCE_S` (60 s) back rather than at this instant: a note whose author's clock is a little behind still
  // matches the REQ instead of never arriving (Logen 2026-11-10, "posts not dropping in").
  assert.ok(open.every(s => s.filter.kinds.includes(1) && s.filter.since <= now + 1 && s.filter.since >= now - 65),
    `since ${open.map(s => now - s.filter.since).join(",")} s back`)
  const fresh = { id: hex(9_999_999), pubkey: follows[150], kind: 1, created_at: now + 60, tags: [], content: "live from a follow", sig: "" }
  open[1].params.onevent(fresh)
  open[1].params.onevent(fresh) // a second relay's copy
  open[0].params.onevent({ ...fresh, id: hex(9_999_998), pubkey: hex(9_999) }) // not a follow: dropped
  for (let i = 0; i < 100 && !/live from a follow/.test(text(m.el)); i++) await tick(50) // a batch waits LIVE_BATCH_MS
  assert.match(text(m.el), /live from a follow/, "drawn on its own")
  assert.equal(text(m.el).match(/live from a follow/g).length, 1, "once, though two relays sent it")
  assert.doesNotMatch(text(m.el), /New Post/, "no pill")
  render(null, m.el)
  for (const k of Object.keys(window)) delete globalThis[k]
  assert.ok(relays.live.every(s => s.closed), "every live REQ closed")
})

test("a live note Haven doesn't answer for still goes in on its own", async () => {
  const relays = gatedRelays()
  const m = mount({ follows: [], relays: { read: [] }, loaded: false })
  await tick(20)
  m.rerender({ follows, relays: { read: [] }, loaded: true })
  const window = { addEventListener() {}, removeEventListener() {}, scrollY: 0, scrollTo() {} }
  Object.assign(globalThis, window)
  try {
    await until(() => relays.pending() === R, "chunk 1 asked")
    relays.releaseChunk()
    await until(() => relays.pending() === 2 * R, "chunks 2 and 3 asked")
    relays.releaseChunk()
    await until(() => /notes saved to your vault/.test(text(m.el)), "the finished sync")
    // From here Haven stalls on saves ("haven: no answer to EVENT in 15000 ms", Logen 2026-11-03).
    m.ctx.vault.feed.event = async () => { throw new Error("haven: no answer to EVENT in 15000 ms") }
    const open = relays.live.filter(s => !s.closed)
    open[0].params.onevent({ id: hex(8_888_888), pubkey: follows[1], kind: 1, created_at: now + 90, tags: [], content: "live while Haven stalls", sig: "" })
    for (let i = 0; i < 100 && !/live while Haven stalls/.test(text(m.el)); i++) await tick(50) // a batch waits LIVE_BATCH_MS
    assert.match(text(m.el), /live while Haven stalls/, "the unsaved note shown, not dropped")
    assert.doesNotMatch(text(m.el), /New Post/, "no pill")
    render(null, m.el)
  } finally { for (const k of Object.keys(window)) delete globalThis[k] }
})

test("Hashtag's new notes arrive live and go in on top on their own; a stranger's stays out; nothing is saved", async () => {
  // By follows (the web of trust), so Hashtag keeps them (Logen 2026-11-04); hex(70_009) is a stranger.
  const tagNote = (id, at, content, pubkey = hex(id)) => ({ id: hex(id), pubkey, kind: 1, created_at: at, tags: [["t", "bitcoin"]], content, sig: "" })
  pool.ensureRelay = async () => ({})
  pool.querySync = async (_, f) => (f["#t"]?.[0] === "bitcoin" ? [tagNote(1, now - 100, "an older tagged note")] : [])
  const live = []
  pool.subscribeMany = (urls, filter, params) => { const sub = { filter, params, closed: false, close() { sub.closed = true } }; live.push(sub); return sub }
  const store = new Map([["nv-feed", JSON.stringify({ mode: "hashtag", tag: "bitcoin" })]])
  const window = { addEventListener() {}, removeEventListener() {}, requestAnimationFrame() { return 0 }, cancelAnimationFrame() {}, scrollY: 0, scrollTo() {}, localStorage: { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, v), removeItem: k => store.delete(k) } }
  Object.assign(globalThis, window)
  try {
    const m = mount({ follows, relays: { read: ["wss://r"] }, loaded: true })
    await until(() => /an older tagged note/.test(text(m.el)), "the first page")
    await until(() => live.some(s => !s.closed), "the live REQ")
    const sub = live.find(s => !s.closed)
    assert.deepEqual(sub.filter["#t"], ["bitcoin"])
    assert.ok(sub.filter.since >= now - 5 && !sub.filter.limit)
    sub.params.onevent(tagNote(2, now + 30, "a new tagged note"))
    sub.params.onevent({ ...tagNote(3, now + 31, "untagged"), tags: [] }) // a relay that ignored #t: dropped
    sub.params.onevent(tagNote(9, now + 32, "a stranger's tagged note", hex(70_009)))
    for (let i = 0; i < 100 && !/a new tagged note/.test(text(m.el)); i++) await tick(50) // a batch waits LIVE_BATCH_MS
    assert.match(text(m.el), /a new tagged note/, "the new note shown on its own")
    assert.doesNotMatch(text(m.el), /untagged/, "a relay that ignored #t: dropped")
    assert.doesNotMatch(text(m.el), /a stranger's tagged note/, "outside the web of trust: dropped")
    assert.ok(text(m.el).indexOf("a new tagged note") < text(m.el).indexOf("an older tagged note"), "on top")
    assert.doesNotMatch(text(m.el), /New Post/)
    assert.deepEqual(await m.ctx.vault.feed.query({ kinds: [1], authors: [hex(2)], limit: 5 }), [], "a stranger feed's note is not saved")
    render(null, m.el)
    assert.ok(live.every(s => s.closed), "the live REQ closed")
  } finally { for (const k of Object.keys(window)) delete globalThis[k] }
})
