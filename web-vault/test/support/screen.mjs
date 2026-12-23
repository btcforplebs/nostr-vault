// Draws a real screen in node: a small document preact can render into, and the .jsx files compiled by Vite's own
// transformer. Then load the screen with `await import(...)`: a static import is linked before the .jsx loader is in. Nothing here reaches the network.
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { h, render } from "preact"

registerHooks({
  load(url, context, next) {
    // "?page=2" loads a screen again as a reloaded page would, with nothing remembered.
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.split("?")[0].endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})

const PROPERTIES = { textarea: { value: "", scrollHeight: 0 }, input: { value: "", checked: false }, button: { disabled: false } }
export class Node {
  constructor(nodeType, localName) {
    Object.assign(this, { nodeType, localName, childNodes: [], parentNode: null, attributes: {}, on: {} }, PROPERTIES[localName])
    this.style = { setProperty() {} }; this.dataset = {}
  }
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
  addEventListener(type, fn) { this.on[type.toLowerCase()] = { type, fn } }
  removeEventListener(type) { delete this.on[type.toLowerCase()] }
  contains(n) { for (; n; n = n.parentNode) if (n === this) return true; return false }
  closest() { return null }
  querySelector() { return null }
  querySelectorAll() { return [] }
  scrollIntoView() {}
  showModal() {}
  close() {}
  focus() {}
  setSelectionRange() {}
  set textContent(t) { this.childNodes = []; this.appendChild(document.createTextNode(t)) }
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  all(pred) { return [...(pred(this) ? [this] : []), ...this.childNodes.flatMap(c => c.all?.(pred) ?? [])] }
}
const quiet = { addEventListener() {}, removeEventListener() {} }
globalThis.document = {
  ...quiet, visibilityState: "visible", body: new Node(1, "body"), head: new Node(1, "head"), documentElement: { clientHeight: 800, style: {} },
  createElement: name => new Node(1, name), createElementNS: (_, name) => new Node(1, name),
  getElementById: () => null, querySelector: () => null, querySelectorAll: () => [],
  createTextNode: data => Object.assign(new Node(3, "#text"), { data: String(data) }),
}
globalThis.addEventListener ??= () => {}
globalThis.removeEventListener ??= () => {}
globalThis.getComputedStyle ??= () => ({ lineHeight: "20", paddingTop: "0", paddingBottom: "0" })
globalThis.requestAnimationFrame ??= f => setTimeout(f, 0)
globalThis.cancelAnimationFrame ??= clearTimeout
globalThis.location ??= { hash: "", hostname: "nostrvault.app", pathname: "/", protocol: "https:" }
globalThis.history ??= { state: null, back() {}, replaceState() {} }
const kept = new Map()
globalThis.localStorage = { getItem: k => kept.get(k) ?? null, setItem: (k, v) => { kept.set(k, String(v)) }, removeItem: k => { kept.delete(k) }, clear: () => kept.clear(), key: i => [...kept.keys()][i] ?? null, get length() { return kept.size } }

/** Until effects and what they started have run. */
export const settle = async (turns = 4) => { for (let i = 0; i < turns; i++) { await new Promise(r => setTimeout(r, 40)); await new Promise(r => setImmediate(r)) } }

/** `Screen` drawn with `props`. `again(props)` draws it with new ones, as its parent would. */
export async function draw(Screen, props) {
  const root = new Node(1, "div")
  const again = async next => { render(h(Screen, next), root); await settle() }
  await again(props)
  const button = label => root.all(n => n.localName === "button" && (typeof label === "string" ? n.textContent.trim() === label : label.test(n.textContent)))[0]
  const fire = async (node, type, extra = {}) => {
    const { type: name, fn } = node.on[type]
    fn.call(node, { type: name, currentTarget: node, target: node, stopPropagation() {}, preventDefault() {}, ...extra })
    await settle()
  }
  return {
    root, again, button, fire, text: () => root.textContent, first: name => root.all(n => n.localName === name)[0],
    press: label => fire(button(label), "click"), type: (node, value) => { node.value = value; return fire(node, "input") },
    unmount: () => render(null, root),
  }
}
