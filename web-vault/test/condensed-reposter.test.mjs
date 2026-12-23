// #4007: in Threaded View a reposted note's line names who reposted it, and that name opens their profile without also
// opening the note, by mouse or keyboard. Test keys only: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { generateSecretKey, finalizeEvent } from "nostr-tools/pure"
import { h, render } from "preact"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})

// Just enough DOM for preact to render into, plus events that bubble and closest(), which the row's handlers use.
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = { setProperty() {} }; this.attributes = {}; this.on = {}; this.onclick = this.onauxclick = this.onkeydown = null }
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
  addEventListener(type, fn) { this.on[type] = fn }
  removeEventListener(type) { delete this.on[type] }
  closest(sel) { const names = sel.split(",").map(s => s.trim()); for (let n = this; n; n = n.parentNode) if (names.includes(n.localName)) return n; return null }
  fire(type, more = {}) { const e = { type, target: this, ...more }; for (let n = this; n; n = n.parentNode) n.on[type]?.call(n, e) }
  all() { return [this, ...this.childNodes.flatMap(c => c.all())] }
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  set textContent(v) { this.childNodes = []; if (v) this.appendChild(document.createTextNode(v)) }
}
globalThis.document = {
  createElement: name => new Node(1, name),
  createElementNS: (_, name) => new Node(1, name),
  createTextNode: data => Object.assign(new Node(3, "#text"), { data: String(data) }),
}
globalThis.location = { hash: "" }
Object.defineProperty(globalThis.navigator, "onLine", { value: true, configurable: true })

const { CondensedNote } = await import("../src/components/CondensedNote.jsx")

const now = Math.floor(Date.now() / 1000)
function line(onOpen) {
  const author = generateSecretKey(), reposter = generateSecretKey()
  const inner = finalizeEvent({ kind: 1, created_at: now - 60, tags: [], content: "the reposted words" }, author)
  const event = finalizeEvent({ kind: 6, created_at: now, tags: [["e", inner.id], ["p", inner.pubkey]], content: JSON.stringify(inner) }, reposter)
  const el = document.createElement("div")
  render(h(CondensedNote, { event, onOpen }), el)
  const attr = (n, k) => n.attributes?.[k] ?? n[k]
  const link = el.all().find(n => n.localName === "a" && attr(n, "href") === `#/profile/${event.pubkey}`)
  return { el, event, inner, link, attr, words: el.all().find(n => n.localName === "p") }
}

test("the reposter's name is a link to their profile, reachable by Tab", () => {
  const { el, link, attr } = line(() => {})
  assert.ok(link, "a link to the reposter's profile")
  assert.notEqual(String(attr(link, "tabIndex") ?? attr(link, "tabindex") ?? 0), "-1")
  assert.ok(link.all().some(n => /author-name/.test(attr(n, "class") ?? attr(n, "className") ?? "")), "it holds the name")
  render(null, el)
})

test("a click or Enter on the reposter doesn't open the note; the rest of the line still does", () => {
  for (const inPlace of [true, false]) {
    let opened = 0
    location.hash = ""
    const { el, link, words, inner } = line(inPlace ? () => opened++ : undefined)
    assert.ok(link, "a link to the reposter's profile")
    const name = link.all().at(-1).parentNode
    name.fire("click", { button: 0 })
    link.fire("keydown", { key: "Enter" })
    assert.equal(opened, 0)
    assert.equal(location.hash, "", "the line leaves the address to the link")
    words.fire("click", { button: 0 })
    if (inPlace) assert.equal(opened, 1)
    else assert.equal(location.hash, `#/thread/${inner.id}`)
    render(null, el)
  }
})

test("the name has a set height and is cut off, so the row stays put when it lands", () => {
  const css = readFileSync(new URL("../src/styles/feeds.css", import.meta.url), "utf8")
  const rule = css.match(/^\.condensed-repost \{([^}]*)\}/m)[1]
  assert.match(rule, /(^|[ ;])height: 14px;/)
  assert.match(rule, /line-height: 14px;/)
  assert.match(rule, /white-space: nowrap; overflow: hidden;/)
  assert.match(rule, /max-width: 120px;/)
  assert.match(css, /^\.condensed-head \.author-name \{[^}]*overflow: hidden; text-overflow: ellipsis; white-space: nowrap;/m)
})
