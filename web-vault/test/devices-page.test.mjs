// Your devices (src/screens/devices/): the words and rows (device-words.js), the #/relay redirect, Tidy's defaults behind
// one constant, and the box's page (BoxDevicesPage.jsx) over a mock box in a small fake DOM. Nothing is sent anywhere.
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

test("#/relay goes to Your devices; a device's page is #/devices/<hex>", () => {
  for (const h of ["#/relay", "#/relay?x=1", "#relay", "#/relay/"]) assert.equal(W.devicesRedirect(h), "#/devices", h)
  for (const h of ["#/devices", "#/relays", "#/settings/relays", "", "#/feed?relay=wss://x"]) assert.equal(W.devicesRedirect(h), null, h)
  assert.equal(W.deviceHash(hex("a")), `#/devices/${hex("a")}`)
  assert.equal(W.deviceOf(hex("a")), hex("a"))
  for (const a of ["", "x", hex("g"), hex("a").slice(1)]) assert.equal(W.deviceOf(a), null, a)
})

test("Logen's 3 open questions use Tidy's defaults, in one constant", () => {
  assert.deepEqual({ ...W.DEVICE_DEFAULTS }, { helperAppName: "Vault Link", autoConnect: true, helperCard: false })
  assert.ok(Object.isFrozen(W.DEVICE_DEFAULTS))
})

test("rows: one list, named by pairing, else by kind and the ID's end; a listed-only device says it keeps your posts", () => {
  const n = h => ({ hex: h, npub: `npub1${h.slice(0, 54)}wxyz` })
  const rows = W.pageRows([n(hex("a")), n(hex("b")), n(hex("c")), n(hex("d"))], [
    { hex: hex("a"), name: "Logen's Mac", role: "mac" }, { hex: hex("b"), name: "", role: "homeVault" }, { hex: hex("d"), name: " ", role: null },
  ])
  assert.deepEqual(rows.map(r => [r.title, r.kind, r.paired]), [
    ["Logen's Mac", "Computer", true], ["Spare phone wxyz", "Spare phone", true], ["Device wxyz", W.LISTED_KIND, false], ["Device wxyz", "Device", true],
  ])
  for (const r of rows) assert.doesNotMatch(`${r.title} ${r.kind}`, JARGON)
  assert.deepEqual(W.pageRows(null, null), [])
})

test("status: only Connected, Last seen …, or why we can't say", () => {
  const now = 100_000
  assert.deepEqual(W.statusWords({ state: "connected" }, now), { dot: "on", text: "Connected" })
  assert.deepEqual(W.statusWords({ state: "online", lastSeen: now - 60 }, now), { dot: "on", text: "Connected" })
  assert.deepEqual(W.statusWords({ state: "offline", lastSeen: now - 7200 }, now), { dot: "off", text: "Last seen 2 h ago" })
  assert.equal(W.statusWords({ state: "offline", lastSeen: null }, now).text, "Not connected")
  assert.equal(W.statusWords({ state: "unknown" }, now).text, "Not seen lately")
  assert.equal(W.statusWords({ state: "unchecked" }, now).text, "Couldn't check")
  assert.equal(W.connectedCount([{ state: "online" }, { state: "offline" }, { state: "connected" }]), "2 of 3 connected")
  assert.equal(W.connectedCount([]), "")
  assert.equal(W.devicesLinkValue(null), null)
  assert.equal(W.devicesLinkValue([]), "Add a device")
  assert.equal(W.devicesLinkValue([{ state: "online" }]), "1 of 1 connected")
})

const mounted = new Set()
test.afterEach(() => { for (const el of mounted) render(null, el); mounted.clear() })
async function mount(fetchImpl = mockBox()) {
  const el = document.createElement("div")
  mounted.add(el)
  render(h(BoxDevicesPage, { ctx: { signer }, api: boxApi({ signer, base: "http://box.test/api/box", fetchImpl }), sync: null }), el)
  for (let i = 0; i < 50 && /Asking the box/.test(el.textContent); i++) await tick(5)
  return el
}

test("on a box: Your devices lists the box's devices with Remove, Add a device shows the code, and the box's ID at the bottom", async () => {
  const el = await mount()
  const t = el.textContent
  assert.match(t, /Your devices/)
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
  assert.match(el.textContent, /Your devices › Add a device/)
  // Remove takes one off and the list reloads.
  fire(buttons(el, "Remove")[0], "click"); await tick(30)
  assert.equal(buttons(el, "Remove").length, 1)
})
