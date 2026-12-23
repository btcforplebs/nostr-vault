// A profile opened before the right relays are known loads again once they are, and what had no gap last time shows
// again after a reload (Tron's review of #4196, 12-23). Real relays on 127.0.0.1 through the real pool, throwaway keys.
import test, { after, afterEach } from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"
import { WebSocketServer } from "ws"
import { createServer } from "vite"
import { h, render } from "preact"
import { useState } from "preact/hooks"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"

// Just enough DOM for preact (as profile-paging.test.mjs).
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null }
  insertBefore(n, ref) { const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
}
globalThis.document = { createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n), createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }) }
const kv = new Map()
Object.defineProperty(globalThis, "localStorage", { configurable: true, value: {
  getItem: k => kv.get(k) ?? null, setItem: (k, v) => kv.set(k, String(v)), removeItem: k => kv.delete(k), key: i => [...kv.keys()][i] ?? null, get length() { return kv.size },
} })
let online = true
Object.defineProperty(globalThis.navigator, "onLine", { configurable: true, get: () => online })
const bus = new EventTarget()
globalThis.addEventListener = bus.addEventListener.bind(bus); globalThis.removeEventListener = bus.removeEventListener.bind(bus)
const setOnline = on => { online = on; if (on) bus.dispatchEvent(new Event("online")) }

const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
const load = p => vite.ssrLoadModule(p)
const { useNoteStream } = await load("/src/screens/ProfileTabs.jsx"), { usePersonLists } = await load("/src/screens/PersonScreen.jsx")
const P = await load("/src/net/person.js"), { pageState } = await load("/src/net/person-pages.js"), { memoryPeople } = await load("/src/net/people-store.js")
const { setDirectoryReadRelays } = await load("/src/net/relay-directory.js"), { pool, verifierReady } = await load("/src/net/pool.js")
const { accountKeys } = await load("/src/haven/vault.js")
pool.idleTimeout = 1000 // else a closed socket's 90 s idle timer keeps the test process up
pool.isOffline = () => !online
const RealWS = globalThis.WebSocket, outside = []
pool._WebSocket = globalThis.WebSocket = class extends RealWS {
  constructor(u, ...a) { if (!/^ws:\/\/127\.0\.0\.1/.test(u)) { outside.push(u); throw new Error(`blocked ${u}`) } super(u, ...a) }
}

const D = 86_400, NOW = Math.floor(Date.now() / 1000) - 600
const tick = ms => new Promise(r => setTimeout(r, ms))
const servers = []
async function relay(evs, mode = "ok") {
  const s = new WebSocketServer({ host: "127.0.0.1", port: 0 })
  await new Promise(r => s.on("listening", r))
  servers.push(s)
  s.on("connection", w => w.on("message", m => {
    const [t, id, f] = JSON.parse(m)
    if (t !== "REQ" || mode === "hang") return
    if (mode === "closed") return w.send(JSON.stringify(["CLOSED", id, "rate-limited: slow down"]))
    for (const e of evs.filter(e => f.authors.includes(e.pubkey) && (f.until == null || e.created_at <= f.until) && (f.since == null || e.created_at >= f.since)).slice(0, f.limit ?? 500)) w.send(JSON.stringify(["EVENT", id, e]))
    w.send(JSON.stringify(["EOSE", id]))
  }))
  return `ws://127.0.0.1:${s.address().port}`
}
const sk = generateSecretKey(), pk = getPublicKey(sk), me = getPublicKey(generateSecretKey())
const note = at => finalizeEvent({ kind: 1, created_at: at, tags: [], content: `at ${at}` }, sk)
const year = Array.from({ length: 400 }, (_, i) => note(NOW - i * D)), sparse = year.filter((_, i) => i % 20 === 0)
const weekly = Array.from({ length: 60 }, (_, i) => note(NOW - i * 7 * D))
await verifierReady
const route = held => { const m = new Map(held.map(e => [e.id, e])); return {
  async query(f) { return [...m.values()].filter(e => f.kinds.includes(e.kind) && f.authors.includes(e.pubkey) && (!f.until || e.created_at <= f.until)).sort((a, b) => b.created_at - a.created_at).slice(0, f.limit) },
  async event(e) { m.set(e.id, e); return { ok: true } },
} }
const listsOf = url => ({ relays: { read: [url], write: [url] }, contacts: null, found: true })
const signIn = pubkey => kv.set("nv-session", JSON.stringify({ pubkey, method: "readonly" }))
const none = await relay([])
/** What a reload leaves: the stores, not the page's memory. */
const reload = () => { P.forgetLists(); pool.coolDowns.clear(); setDirectoryReadRelays([none]) }
const { subscribeEose } = pool
/** The person's 10002, as the index relays would answer it. */
const tenThousandTwo = url => { const e = finalizeEvent({ kind: 10002, created_at: NOW, tags: [["r", url]], content: "" }, sk); pool.subscribeEose = (_, f, p) => { queueMicrotask(() => { p.onevent?.(e); p.onclose?.() }) } }
afterEach(() => { online = true; pool.subscribeEose = subscribeEose; P.setPeopleStore(null); kv.clear() })
after(async () => { pool.destroy(); for (const s of servers) { for (const c of s.clients) c.terminate(); s.close() } await vite.close(); assert.deepEqual(outside, []) })

function show(Screen) {
  const el = document.createElement("div")
  render(h(Screen), el)
  return () => render(null, el)
}
// Pages as the footer does while it is in view, until `ok` or `ms` have passed.
async function page(out, ok, ms = 8000) {
  for (const t0 = Date.now(); Date.now() - t0 < ms && !ok(out.s);) {
    if (out.s && !out.s.opening && !out.s.paging && out.s.hasMore && !out.s.silent) out.s.loadOlder()
    await tick(20)
  }
  return out.s
}
const skips = (l, d = 1) => l.findIndex((e, i) => i > 0 && l[i - 1].created_at - e.created_at > d * D)
/** The notes part of PersonScreen, with its own relay list hook. */
const personNotes = (out, vault) => () => {
  const book = P.personBook(pk), { listsP } = usePersonLists(pk)
  out.s = useNoteStream(async show => pageState(book, await P.openPersonNotes(vault, pk, listsP, { show, cursors: book, limit: 300 })), async () => pageState(book, await P.olderPersonNotes(vault, pk, book)), [pk, listsP])
  return null
}
const ownNotes = (out, vault, urls) => () => {
  const book = P.ownBook(pk), [relays, set] = useState(urls)
  out.set = set
  out.s = useNoteStream(async show => pageState(book, await P.openOwnNotes(vault, pk, relays, { show, book, sure: relays.length > 1 || !out.standIn })), async () => pageState(book, await P.ownOlder(vault, pk, { book })), [relays.join()])
  return null
}

test("your own profile, opened before your relay list is in, loads again with it", async () => {
  reload()
  const def = await relay(sparse), mine = await relay(year), out = {}, close = show(ownNotes(out, { outbox: route([]) }, [def]))
  await page(out, s => s && !s.opening && !s.hasMore)
  assert.equal(out.s.items.length, 20, "all the stand-in has")
  out.set([mine, def])
  await page(out, s => s.items.length === 400 && !s.hasMore)
  assert.deepEqual([out.s.items.length, skips(out.s.items), out.s.hasMore], [400, -1, false])
  close()
})

test("someone's profile opened offline uses the relay list kept for them, and asks again once online", async () => {
  for (const [kept, during] of [[true], [false], [true, "online again while the kept lists are read"]]) {
    reload()
    online = false
    const real = await relay(year), out = {}
    tenThousandTwo(real)
    P.setPeopleStore({ get: async () => ({ notes: [year[0], ...year.slice(300, 340)], lists: during ? listsOf(none) : kept ? listsOf(real) : undefined }), put: async () => {} })
    assert.deepEqual((await P.offlinePersonLists(pk)).relays.write.includes(real), kept && !during)
    const close = show(personNotes(out, { feed: route([]) }))
    if (during) online = true // no event: it went unheard
    else {
      await page(out, s => s?.silent)
      assert.equal(out.s.items.length, 1, "what is saved lies under a gap")
      setOnline(true)
    }
    await page(out, s => s.items.length === 400 && !s.hasMore)
    assert.deepEqual([out.s.items.length, skips(out.s.items), out.s.hasMore], [400, -1, false], during ?? (kept ? "kept list" : "no list kept"))
    close()
  }
})

test("a newer relay list with other relays loads their notes again; the same relays in another order don't", async () => {
  reload()
  const was = await relay(sparse), real = await relay(year), out = {}
  P.setPeopleStore({ get: async () => ({ notes: [], lists: listsOf(was) }), put: async () => {} })
  tenThousandTwo(real)
  const close = show(personNotes(out, { feed: route([]) }))
  await page(out, s => s && s.items.length === 400 && !s.hasMore)
  assert.deepEqual([out.s.items.length, skips(out.s.items)], [400, -1])
  close()
  assert.equal(P.sameRelays({ relays: { read: ["wss://a", "wss://b/"], write: [] } }, { relays: { read: ["wss://B", "wss://a"], write: [] } }), true)
  assert.equal(P.sameRelays({ relays: { read: [], write: ["wss://a"] } }, { relays: { read: [], write: ["wss://b"] } }), false)
})

test("a weekly poster's saved posts show again after a reload: offline, or while a relay refuses or doesn't answer", async () => {
  signIn(me)
  const people = memoryPeople(), good = await relay(weekly)
  const visit = async (urls, ok, ms) => {
    reload(); P.setPeopleStore(people)
    await people.put(pk, { lists: { relays: { read: urls, write: urls }, contacts: null, found: true } })
    pool.subscribeEose = () => {} // the newer list never comes
    const out = {}, close = show(personNotes(out, { feed: route([]) })), t0 = Date.now()
    await page(out, ok, ms)
    const s = out.s; close()
    return { n: s.items.length, ms: Date.now() - t0, skips: skips(s.items, 7) }
  }
  assert.equal((await visit([good], s => s && !s.opening && !s.hasMore)).n, 60)
  await tick(P.KEEP_WRITE_MS + 200) // the people store's write
  online = false
  // The people store has their newest 50 and 20 more of their own: the part without a gap is the 50.
  assert.deepEqual(await visit([good], s => s?.silent).then(r => [r.n, r.skips]), [50, -1])
  online = true
  for (const mode of ["closed", "hang"]) {
    const r = await visit([good, await relay([], mode)], s => s && s.items.length >= 50, 3000)
    assert.ok(r.n >= 50 && r.ms < 1500 && r.skips === -1, `${mode}: ${JSON.stringify(r)}`)
  }
})

test("your own weekly profile shows whole after a reload offline, but not a part no relay was read for", async () => {
  signIn(pk)
  const good = await relay(weekly), vault = { outbox: route([]) }
  const visit = async ok => { reload(); const out = {}, close = show(ownNotes(out, vault, [good])); await page(out, ok); close(); return out.s.items }
  assert.equal((await visit(s => s && !s.opening && !s.hasMore)).length, 60)
  await vault.outbox.event(note(NOW - 900 * D)) // an import from long before
  online = false
  const l = await visit(s => s?.silent)
  assert.deepEqual([l.length, skips(l, 7)], [60, -1])
  const [k] = accountKeys(pk)
  assert.match(k, /^nv-profile-whole:/, "sign-out takes it")
  kv.delete("nv-session")
  P.ownBook(pk).keep(l)
  assert.equal(Object.keys(JSON.parse(kv.get(k))).length, 1)
  kv.delete(k); P.ownBook(pk).keep(l)
  assert.equal(kv.has(k), false, "nothing is written once signed out")
  // The vault emptied since: nothing from before counts.
  signIn(pk); kv.set(k, JSON.stringify({ [pk]: { to: NOW, from: NOW - 1000 * D } }))
  reload()
  const book = P.ownBook(pk)
  await P.openOwnNotes({ outbox: route([]) }, pk, [good], { book })
  assert.equal(book.kept, null)
})

test("a post dated ahead doesn't make posts saved later count as part of the last visit", async () => {
  const { wholeMark, wholePart, run } = await load("/src/net/person-pages.js")
  const ahead = { id: "f".repeat(64), created_at: NOW + 30 * D }, later = { id: "e".repeat(64), created_at: NOW + 20 * D }
  for (const ids of [true, false]) {
    const mark = wholeMark([ahead, ...weekly.slice(0, 20)], { ids, now: NOW + 60 })
    assert.equal(run([ahead, ...weekly], wholePart([ahead, ...weekly], mark), NOW + 60).length, 20 + 1, "the same list shows as it did")
    const held = [ahead, later, ...weekly]
    assert.equal(run(held, wholePart(held, mark), NOW + 40 * D).length, 1, "a post from after that visit has an unknown stretch under it")
  }
})

test("a list read from stand-in relays vouches for nothing once your own relays are known", async () => {
  signIn(pk)
  reload()
  const def = await relay(sparse), mine = await relay(year, "closed"), vault = { outbox: route([]) }, out = { standIn: true }
  const close = show(ownNotes(out, vault, [def]))
  await page(out, s => s && !s.opening && !s.hasMore)
  assert.equal(out.s.items.length, 20)
  out.set([mine, def])
  await tick(50)
  await page(out, s => !s.opening, 3000)
  assert.equal(out.s.items.length, 1, "its 20-day pauses may hide posts of the relay that refused")
  close()
  // What an earlier visit read from your own relays stays, and a list from the stand-ins doesn't replace it.
  const k = `nv-profile-whole:${pk}`, sure = { to: NOW, from: NOW - 400 * D, sure: true }
  kv.set(k, JSON.stringify({ [pk]: sure }))
  reload()
  await P.openOwnNotes(vault, pk, [def], { sure: false })
  assert.deepEqual(JSON.parse(kv.get(k))[pk], sure)
  assert.equal((await P.openOwnNotes(vault, pk, [mine, def], {})).length, 20)
})

test("the kept part is only what is still held of it, and at most 50 profiles are kept", async () => {
  const { WHOLE_IDS, wholeMark, wholePart, run } = await load("/src/net/person-pages.js")
  const mark = wholeMark(weekly, { ids: true }), n = drop => wholePart(weekly.filter((_, i) => !drop.includes(i)), mark).size
  assert.equal(mark.ids.length, WHOLE_IDS)
  assert.deepEqual([n([]), n([0]), n([10]), n([55])], [50, 49, 10, 50], "it ends at the first note that isn't there any more")
  assert.equal(wholePart([], mark).size, 0)
  assert.equal(wholeMark([]), null)
  // A note from after that visit has an unknown stretch under it.
  const later = [{ id: "f".repeat(64), created_at: NOW + 7 * D }, ...weekly]
  assert.equal(run(later, wholePart(later, mark), NOW + 8 * D).length, 1)
  signIn(me)
  for (let i = 0; i < 55; i++) { const p = String(i).padStart(64, "a"), b = P.personBook(p); await P.openPersonNotes({ feed: route([]) }, p, Promise.resolve({ relays: { read: [], write: [] } }), { cursors: b, sync: async () => 0, read: async () => [] }); b.keep([weekly[0]]) }
  const held = Object.keys(JSON.parse(kv.get(`nv-profile-whole:${me}`)))
  assert.deepEqual([held.length, held.at(-1)], [50, "54".padStart(64, "a")])
})
