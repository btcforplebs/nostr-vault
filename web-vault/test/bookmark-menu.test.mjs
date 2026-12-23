// The bookmark items as they are drawn and tapped: in a note's ••• menu, for a bookmark whose post isn't here, and in
// the Reader. Throwaway key, a pretend signer and relay; nothing leaves this process.
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { h, render } from "preact"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { bookmarkIntents, bookmarksAnswer } from "../src/napplet/reader-bookmarks.js"
import { createBus } from "../src/napplet/bus.js"
import { READER_DTAG } from "../src/napplet/first-party-list.js"

// Just enough DOM for preact, with taps.
class Node {
  constructor(t, l) { this.nodeType = t; this.localName = l; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {}; this.listeners = {}; this.onclick = null }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) { n.parentNode?.removeChild(n); const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(t, f) { this.listeners[t] = f }
  removeEventListener(t) { delete this.listeners[t] }
  get text() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.text).join("") }
  all(name) { return this.childNodes.flatMap(c => (c.nodeType === 3 ? [] : [...(c.localName === name ? [c] : []), ...c.all(name)])) }
  tap() { const e = { type: "click", target: this }; this.listeners.click?.call(this, e) }
}
globalThis.document = { createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n), createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }) }
globalThis.addEventListener ??= () => {}
globalThis.removeEventListener ??= () => {}

const vite = await createServer({ root: fileURLToPath(new URL("..", import.meta.url)), configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
after(() => vite.close())
const { BookmarkMenuItem, MissingBookmark, bookmarkWithFeedback } = await vite.ssrLoadModule("/src/components/BookmarkMenuItem.jsx")
const { loadBookmarks, changeBookmark } = await vite.ssrLoadModule("/src/net/bookmarks.js")
const { currentToasts } = await vite.ssrLoadModule("/src/components/Toast.jsx")

/** `check` once it holds: preact draws and starts its effects a little later. */
async function soon(check) { for (let i = 0; ; i++) { try { return check() } catch (e) { if (i > 100) throw e } await new Promise(r => setTimeout(r, 30)) } }
const tick = () => new Promise(r => setTimeout(r, 80))
const id = n => String(n).padStart(64, "0"), entry = `e:${id(1)}`
const b64 = s => Buffer.from(s).toString("base64"), pill = () => { const t = currentToasts().at(-1); return [t.message, t.icon, t.tone ?? "accent"] }
async function account(tags, held, crypto = {}) {
  const sk = generateSecretKey(), me = getPublicKey(sk)
  let list = finalizeEvent({ kind: 10003, created_at: 1700000000, tags, content: held ? b64(JSON.stringify(held)) : "" }, sk)
  const ctx = { session: { pubkey: me, method: "local" }, signer: { crypto: { encrypt: async (_p, t) => b64(t), decrypt: async (_p, c) => Buffer.from(c, "base64").toString(), ...crypto } } }
  const opts = { latest: async () => ({ event: list, checked: true }), publish: async (_c, kind, t, { content }) => { list = finalizeEvent({ kind, tags: t, content, created_at: list.created_at + 1 }, sk); return { event: list } } }
  await loadBookmarks(ctx, opts)
  return { ctx, opts, list: () => list }
}
const labels = el => el.all("button").map(b => b.text)
async function drawn(vnode) { const el = document.createElement("div"); render(vnode, el); await tick(); return el }

test("the items follow where the bookmark is, and change with it", async () => {
  const acc = await account([], null), el = await drawn(h(BookmarkMenuItem, { ctx: acc.ctx, note: { id: id(1), kind: 1, pubkey: id(2), tags: [] } }))
  await soon(() => assert.deepEqual(labels(el), ["Bookmark", "Bookmark privately"]))
  for (const [change, now] of [["makePrivate", ["Remove private bookmark", "Make bookmark public"]], ["makePublic", ["Remove Bookmark", "Make bookmark private"]], ["remove", ["Bookmark", "Bookmark privately"]]]) {
    await changeBookmark(acc.ctx, entry, change, acc.opts)
    await soon(() => assert.deepEqual(labels(el), now, change))
  }
  render(null, el)
  const ro = await drawn(h(BookmarkMenuItem, { ctx: { ...acc.ctx, signer: { readOnly: true } }, entry }))
  assert.equal(ro.childNodes.length, 0, "a read-only sign-in can't sign")
})

test("the pills: what was done, that it is already private, or that nothing was changed and why", async () => {
  const acc = await account([], [["e", id(1)]])
  assert.equal(await bookmarkWithFeedback(acc.ctx, entry, "add", acc.opts), true)
  assert.deepEqual(pill(), ["Already bookmarked privately", "lock", "accent"])
  await bookmarkWithFeedback(acc.ctx, entry, "makePublic", acc.opts)
  assert.deepEqual(pill(), ["Bookmark is public now", "bookmark", "accent"])
  assert.deepEqual(acc.list().tags, [["e", id(1)]])
  const shut = await account([], [["e", id(1)]], { decrypt: async () => "" })
  assert.equal(await bookmarkWithFeedback(shut.ctx, entry, "makePublic", shut.opts), false)
  assert.deepEqual(pill(), ["Your private bookmarks couldn't be opened, so nothing was changed", "warn", "error"])
  await bookmarkWithFeedback(shut.ctx, entry, "add", { ...shut.opts, latest: async () => ({ event: shut.list(), checked: false }) })
  assert.match(pill()[0], /^Bookmark not saved: your relays didn't answer/)
})

test("a bookmark whose post isn't here says so, names it, and has the same items", async () => {
  const acc = await account([], [["e", id(1)]]), el = await drawn(h(MissingBookmark, { ctx: acc.ctx, entry }))
  assert.match(el.text, /Not found on your relays/); assert.ok(el.text.includes(id(1)))
  el.all("button")[0].tap()
  await soon(() => assert.deepEqual(labels(el).slice(1), ["Remove private bookmark", "Make bookmark public"]))
  render(null, el)
})

test("the Reader names what it couldn't show, and may open the menu of your own bookmarks only", async () => {
  const a = bookmarksAnswer({ public: [null], private: [null], entries: { public: ["e:x"], private: ["a:30023:y:z"] } }, "", () => true)
  assert.deepEqual(a.missing, { public: ["e:x"], private: ["a:30023:y:z"] })
  const bus = createBus(), opened = [], reader = { dTag: READER_DTAG, send() {} }
  bookmarkIntents({ bus, me: { dTag: "shell", send() {} }, verify: () => true, read: async () => ({}), onChange: () => () => {}, has: x => x === entry, onMenu: x => opened.push(x) })
  const menu = (from, payload) => bus.invoke(from, { archetype: "bookmarks", action: "menu", payload })
  assert.equal((await menu({ dTag: "nv-compose", send() {} }, { entry })).ok, false)
  assert.equal((await menu(reader, { entry: "e:other" })).ok, false)
  assert.equal((await menu(reader, { entry })).ok, true)
  assert.deepEqual(opened, [entry])
})
