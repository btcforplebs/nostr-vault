// A small fake page for drawing the real message components, with every way out to the network counted in `asked`: fetch,
// WebSocket, Image, XMLHttpRequest, EventSource, and any element with an address to load.
import { after } from "node:test"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"

export const asked = []
export class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = { setProperty() {} }; this.attributes = {}; this.dataset = {}; this.on = {} }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) { n.parentNode?.removeChild(n); const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v); if (["src", "poster", "srcset"].includes(k) || (k === "href" && this.localName === "link")) asked.push(`${this.localName} ${v}`) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(k, f) { this.on[k.toLowerCase()] = () => f.call(this, { type: k, stopPropagation() {} }) }
  removeEventListener() {}
  get text() { return this.nodeType === 3 ? this.data : this.childNodes.map(n => n.text).join("") }
  all(f) { return [...(f(this) ? [this] : []), ...this.childNodes.flatMap(n => (n.all ? n.all(f) : []))] }
  cls(c) { return this.all(n => String(n.attributes?.class ?? "").split(" ").includes(c)) }
}
globalThis.document = {
  createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n),
  createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }), head: new Node(1, "head"), body: new Node(1, "body"), addEventListener() {}, removeEventListener() {}, visibilityState: "visible",
}
globalThis.location = new URL("https://vault.example/#/messages")
const count = (name, C) => { globalThis[name] = C }
count("WebSocket", class { constructor(u) { asked.push(`ws ${u}`); throw new Error("no network in tests") } })
count("Image", class { set src(u) { asked.push(`image ${u}`) } })
count("XMLHttpRequest", class { open(_, u) { asked.push(`xhr ${u}`) } send() {} })
count("EventSource", class { constructor(u) { asked.push(`es ${u}`) } })
const realFetch = globalThis.fetch
globalThis.fetch = async u => { asked.push(`fetch ${u?.url ?? u}`); throw new Error("no network in tests") }

const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
after(async () => { globalThis.fetch = realFetch; await vite.close() })
export const load = p => vite.ssrLoadModule(p)
