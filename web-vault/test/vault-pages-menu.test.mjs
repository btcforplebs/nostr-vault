// The Vault menu top left lists the Vault's pages. Messages was one of them (Logen, 2026-11-03) until it took Search's
// tab (Logen 12-02): now no list wears the envelope, the menu has no Messages item, and the Messages page no menu.
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { h, render } from "preact"
import { act } from "preact/test-utils"

class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {}; this.on = {} }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) { n.parentNode?.removeChild(n); const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(type, fn) { this.on[type] = fn }
  removeEventListener() {}
  contains(n) { for (; n; n = n.parentNode) if (n === this) return true; return false }
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  set textContent(v) { this.childNodes = []; if (v) this.appendChild(document.createTextNode(v)) }
}
globalThis.document = { createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n), createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }) }
globalThis.addEventListener = () => {}
globalThis.removeEventListener = () => {}
globalThis.location = { hash: "#/vault" }

const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
after(() => vite.close())
const { VaultPagesMenu, pagesMenuText } = await vite.ssrLoadModule("/src/screens/VaultPagesMenu.jsx")
const { MODES } = await vite.ssrLoadModule("/src/net/vault-lists.js")
const src = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
const all = (n, pred, out = []) => { if (pred(n)) out.push(n); for (const c of n.childNodes ?? []) all(c, pred, out); return out }
const click = n => { const [type, fn] = Object.entries(n.on).find(([k]) => /^click$/i.test(k)); fn.call(n, { type, target: n }) } // preact's proxy reads its handlers off `this`

test("the pill names the page open and dots for news elsewhere; no message count", () => {
  assert.equal(pagesMenuText("followers", new Set()).page.title, "Followers")
  assert.equal(pagesMenuText("bookmarks", new Set()).page.title, "Bookmarks")
  assert.equal(pagesMenuText("messages", new Set()).page, MODES[0], "Messages is not a Vault page any more")
  assert.equal(pagesMenuText("notes", new Set()).elsewhere, false)
  assert.equal(pagesMenuText("notes", new Set(["zaps"])).elsewhere, true)
  assert.equal(pagesMenuText("notes", new Set()).title, "Vault: Notes")
  assert.equal(pagesMenuText("notes", new Set()).count, undefined)
})

test("the menu lists the Vault's pages, then Bookmarks, Emoji and Notifications, then the Dashboard; a pick opens the page", async () => {
  const host = new Node(1, "div"), picked = []
  const ctx = { session: { pubkey: "a".repeat(64) }, account: { follows: [] }, vault: {} }
  await act(() => render(h(VaultPagesMenu, { ctx, current: "followers", onPick: id => picked.push(id) }), host))
  const pill = all(host, n => n.localName === "button" && n.attributes["aria-haspopup"] === "menu")[0]
  assert.match(pill.textContent, /Followers/)
  await act(() => click(pill))
  const items = all(host, n => n.attributes?.role === "menuitem").map(n => n.textContent)
  assert.deepEqual(items, [...MODES.map(m => m.title), "Bookmarks", "Emoji", "Notifications", "Vault Dashboard"], "no Refresh, no Messages")
  await act(() => click(all(host, n => n.attributes?.role === "menuitem" && n.textContent === "Notes")[0]))
  assert.deepEqual(picked, ["notes"], "a list switches in place on the Vault tab")
  if (!all(host, n => n.attributes?.role === "menuitem").length) await act(() => click(pill))
  await act(() => click(all(host, n => n.attributes?.role === "menuitem" && n.textContent === "Bookmarks")[0]))
  assert.equal(location.hash, "#/bookmarks", "Bookmarks opens as its own page")
  await act(() => render(null, host))
})

test("without onPick (another page wears the menu) a list opens at #/vault/<mode>", async () => {
  const host = new Node(1, "div")
  const ctx = { session: { pubkey: "a".repeat(64) }, account: { follows: [] }, vault: {} }
  location.hash = "#/bookmarks"
  await act(() => render(h(VaultPagesMenu, { ctx, current: "bookmarks" }), host))
  const pill = all(host, n => n.localName === "button" && n.attributes["aria-haspopup"] === "menu")[0]
  assert.match(pill.textContent, /Bookmarks/)
  await act(() => click(pill))
  await act(() => click(all(host, n => n.attributes?.role === "menuitem" && n.textContent === "Followers")[0]))
  assert.equal(location.hash, "#/vault/followers")
  await act(() => render(null, host))
})

test("no Vault list wears the envelope; Messages is a page of its own, without the Vault menu, on both layouts", () => {
  const vault = src("src/screens/VaultScreen.jsx")
  assert.doesNotMatch(vault, /href="#\/messages"/, "the toolbar envelope is gone")
  assert.doesNotMatch(vault, /ICONS\.envelope/)
  assert.match(vault, /<VaultPagesMenu ctx=\{ctx\} current=\{mode\}/)
  assert.match(src("main.jsx"), /route === "messages" && <MessagesScreen ctx=\{ctx\} \/>/)
  assert.doesNotMatch(src("src/screens/MessagesScreen.jsx"), /VaultPagesMenu|vaultMenu/)
  assert.doesNotMatch(src("src/napplet/MessagesPane.jsx"), /VaultPagesMenu|vaultMenu/)
  assert.doesNotMatch(src("src/screens/VaultPagesMenu.jsx"), /#\/messages/)
  assert.match(src("src/desktop/DesktopShell.jsx"), /<MessagesPane ctx=\{ctx\} open=\{dm\} \/>/, "the desktop's column: the Messages napplet, no menu")
})
