// Linux window voice rooms (Logen 12-06, option 1): no packaged WebKitGTK can join a room, whatever it claims, so Join
// always hands the room to the default browser, and the room says so with the link. A browser joins in place.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { registerHooks } from "node:module"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { h, render } from "preact"
import { groupRef } from "../src/net/group-ref.js"
import { openVoiceInBrowser, voiceHandoffUrl, voiceNeedsBrowser } from "../src/net/voice-handoff.js"

const LINUX_UA = "Mozilla/5.0 (X11; Linux aarch64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15 NostrVaultLinux/1"
const FIREFOX_UA = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
const ref = groupRef("wss://pyramid.example", "talk").ref

test("the Linux window always hands voice to the browser, whatever its WebKit has; a browser never does", () => {
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: LINUX_UA } }), true, "no WebRTC: Debian, Ubuntu, Fedora, the Flatpak")
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: LINUX_UA }, RTCPeerConnection: function () {} }), true,
    "Arch: RTCPeerConnection is there, and no room can be joined with it")
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: FIREFOX_UA }, RTCPeerConnection: function () {} }), false)
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: FIREFOX_UA } }), false,
    "a browser never hands off to itself, even one without WebRTC")
  assert.equal(voiceNeedsBrowser(undefined), false)
})

test("the handoff opens the group's page at nostrvault.app, off the window's own origin", () => {
  const url = voiceHandoffUrl(ref)
  assert.match(url, /^https:\/\/nostrvault\.app\/vault\/#\/group\//)
  assert.ok(url.endsWith(encodeURIComponent("pyramid.example'talk")), url)
  const opened = []
  openVoiceInBrowser(ref, { open: (...a) => opened.push(a) })
  assert.deepEqual(opened, [[url, "_blank", "noopener"]])
  assert.doesNotThrow(() => openVoiceInBrowser(ref, { open: () => { throw new Error("blocked") } }))
})

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
// Just enough DOM for preact, with taps.
class Node {
  constructor(t, l) { this.nodeType = t; this.localName = l; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {}; this.listeners = {}; this.onclick = null }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, at) { n.parentNode?.removeChild(n); const i = at ? this.childNodes.indexOf(at) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(t, f) { this.listeners[t] = f }
  removeEventListener(t) { delete this.listeners[t] }
  get text() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.text).join("") }
  all(name) { return this.childNodes.flatMap(c => (c.nodeType === 3 ? [] : [...(c.localName === name ? [c] : []), ...c.all(name)])) }
  tap(label) { const b = this.all("button").find(x => x.text === label); assert.ok(b, `a ${label} button`); b.listeners.click.call(b, { type: "click", target: b }) }
}
const soon = async check => { for (let i = 0; ; i++) { try { return check() } catch (e) { if (i > 100) throw e } await new Promise(r => setTimeout(r, 20)) } }

test("the room says it opened in the browser, with Open again and Copy link; only looked at, it offers to open", async t => {
  const was = { document: globalThis.document, open: globalThis.open, clip: Object.getOwnPropertyDescriptor(globalThis.navigator, "clipboard") }
  globalThis.document = { createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n), createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }),
    addEventListener() {}, removeEventListener() {}, execCommand: () => false }
  const opened = [], copied = []
  globalThis.open = (...a) => opened.push(a)
  const clipboard = writeText => Object.defineProperty(globalThis.navigator, "clipboard", { configurable: true, value: { writeText } })
  clipboard(async x => { copied.push(x) })
  t.after(() => {
    globalThis.document = was.document; globalThis.open = was.open
    if (was.clip) Object.defineProperty(globalThis.navigator, "clipboard", was.clip); else delete globalThis.navigator.clipboard
  })
  const { VoiceInBrowser } = await import("../src/components/VoiceInBrowser.jsx")
  const url = voiceHandoffUrl(ref), el = new Node(1, "div"), buttons = () => el.all("button").map(b => b.text)

  render(h(VoiceInBrowser, { groupRef: ref, opened: true }), el)
  assert.match(el.text, /^The voice room opened in your browser/)
  assert.match(el.text, /Nothing opened\? Copy the link/)
  assert.deepEqual(buttons(), ["Open again", "Copy link"])
  assert.equal(opened.length, 0, "drawing it opens nothing: Join's own tap did")
  el.tap("Open again")
  assert.deepEqual(opened, [[url, "_blank", "noopener"]])
  el.tap("Copy link")
  await soon(() => assert.deepEqual(buttons(), ["Open again", "Copied"]))
  assert.deepEqual(copied, [url])
  clipboard(async () => { throw new Error("no clipboard") })
  el.tap("Copied")
  await soon(() => assert.equal(el.all("a")[0]?.text, url, "a copy that failed shows the link"))
  assert.deepEqual(buttons(), ["Open again", "Copy link"])
  render(null, el)

  render(h(VoiceInBrowser, { groupRef: ref }), el)
  assert.match(el.text, /^Voice rooms open in your browser/)
  assert.doesNotMatch(el.text, /opened/, "nothing was opened yet")
  el.tap("Open in browser")
  await soon(() => assert.deepEqual(buttons(), ["Open again", "Copy link"]))
  assert.equal(opened.length, 2)
  render(null, el)
})
