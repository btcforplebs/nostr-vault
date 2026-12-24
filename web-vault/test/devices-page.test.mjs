// Your devices (src/screens/devices/): the #/relay and #/devices redirects (off a box there is no devices page), and the box's page (BoxDevicesPage.jsx) over a mock box in a small fake DOM. Nothing is sent anywhere.
import test from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"
import { generateSecretKey, finalizeEvent } from "nostr-tools/pure"
import { createServer } from "vite"
import { h, render } from "preact"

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

globalThis.confirm = () => true
const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
const { BoxDevicesPage } = await vite.ssrLoadModule("/src/screens/devices/box/BoxDevicesPage.jsx")
const { boxApi } = await vite.ssrLoadModule("/src/box/api.js")
const { mockBox } = await vite.ssrLoadModule("/src/box/mock.js")
const W = await vite.ssrLoadModule("/src/screens/devices/device-words.js")
test.after(() => vite.close())

const signer = { signEvent: async t => finalizeEvent(t, generateSecretKey()) }
const tick = (ms = 0) => new Promise(r => setTimeout(r, ms))
const all = (n, out = []) => { if (n.nodeType === 1) out.push(n); n.childNodes.forEach(c => all(c, out)); return out }
const fire = (n, name, extra = {}) => {
  const type = Object.keys(n.on ?? {}).find(k => k.toLowerCase() === name)
  if (!type) throw new Error(`no ${name} listener on ${n.localName}`)
  return n.on[type].call(n, { type, currentTarget: n, target: n, preventDefault() {}, stopPropagation() {}, ...extra })
}
const buttons = (el, label) => all(el).filter(n => n.localName === "button" && n.textContent === label)
const hex = c => c.repeat(64)

// Labels on these screens never use the old jargon (plan §4).
const JARGON = /\bmesh\b|\bnpub\b|\bfips\b|desktop vault|mobile vault|browser vault|\bpair(ed|ing)?\b|\bsync\b|\bpeers?\b/i

test("#/relay goes to a box's Your devices; off a box #/relay and #/devices go to the Vault Dashboard", () => {
  for (const h of ["#/relay", "#/relay?x=1", "#relay", "#/relay/"]) assert.equal(W.devicesRedirect(h, { box: true }), "#/devices", h)
  for (const h of ["#/devices", "#/relays", "#/settings/relays", "", "#/feed?relay=wss://x"]) assert.equal(W.devicesRedirect(h, { box: true }), null, h)
  for (const h of ["#/relay", "#relay", "#/devices", "#/devices/" + hex("a")]) assert.equal(W.devicesRedirect(h), "#/vault?sheet=dashboard", h)
  for (const h of ["#/relays", "#/settings/relays", "", "#/feed?relay=wss://x"]) assert.equal(W.devicesRedirect(h), null, h)
})

const mounted = new Set()
test.afterEach(() => { for (const el of mounted) render(null, el); mounted.clear() })
async function mount(fetchImpl = mockBox(), props = {}) {
  const el = document.createElement("div")
  mounted.add(el)
  render(h(BoxDevicesPage, { ctx: { signer }, api: boxApi({ signer, base: "http://box.test/api/box", fetchImpl }), sync: null, ...props }), el)
  for (let i = 0; i < 50 && /Asking the box/.test(el.textContent); i++) await tick(5)
  return el
}

test("on a box: Your devices lists the box's devices with Remove, Add a device shows the code, and the box's ID at the bottom", async () => {
  const el = await mount()
  const t = el.textContent
  assert.match(t, /Vault Mesh/)
  assert.match(t, /On your box/)
  assert.match(t, /Phone/)
  assert.match(t, /Phone or tablet · Last seen 2 min ago/)
  assert.match(t, /Computer/, "a nameless device is called by its kind")
  assert.match(t, /This box's ID/)
  assert.match(t, /npub1zzzz…zzzz/)
  assert.doesNotMatch(t, JARGON, t)
  assert.equal(buttons(el, "Remove").length, 2)
  // Add a device: the box shows its code.
  fire(buttons(el, "Add a device")[0], "click"); await tick(30)
  assert.match(el.textContent, /Scan this code with your phone/)
  assert.match(el.textContent, /Vault Mesh › Add a device/)
  // Remove takes one off and the list reloads.
  fire(buttons(el, "Remove")[0], "click"); await tick(30)
  assert.equal(buttons(el, "Remove").length, 1)
})

test("on a box: a remove the box couldn't save says so, and the page shows when it is saved", async () => {
  const real = mockBox()
  let full = true, reads = 0
  const box = async (url, opts = {}) => {
    const r = await real(url, opts)
    if (!full || !/\/devices(\/remove)?$/.test(new URL(url).pathname)) return r
    if (!opts.method || opts.method === "GET") reads++
    const body = await r.json()
    Object.assign(body.devices?.devices ? body.devices : body, { unsaved: true })
    return new Response(JSON.stringify(body), { status: r.status, headers: { "Content-Type": "application/json" } })
  }
  full = false
  const el = await mount(box, { poll: 20 })
  assert.doesNotMatch(el.textContent, /couldn't save/)
  full = true
  fire(buttons(el, "Remove")[0], "click"); await tick(30)
  assert.equal(buttons(el, "Remove").length, 1)
  assert.match(el.textContent, /couldn't save the last change.*a device you removed can still reach your vault/)
  assert.doesNotMatch(el.textContent, JARGON)
  full = false; await tick(60)
  assert.ok(reads > 0)
  assert.doesNotMatch(el.textContent, /couldn't save/)
})
