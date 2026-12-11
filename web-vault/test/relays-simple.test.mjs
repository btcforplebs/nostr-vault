// W-O6 (outbox model): the simple Relays view, its approved words (§2), warnings, Recommended badge and the
// recommended set (§3, Logen 2026-11-29: primal + btcforplebs, damus out, never nos.lol). Nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { h, render } from "preact"
import { RECOMMENDED_RELAYS, publishRelays } from "../src/net/pool.js"
import { NEW_ACCOUNT_RELAYS, newAccountTemplates } from "../src/net/new-account.js"
import { relayTags, relayProblem } from "../src/net/list-edit.js"
import { RELAY_WARNINGS, relayWarnings, recommendedRows, isRecommended } from "../src/net/relay-warnings.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { RelaysSimple } = await import("../src/screens/RelaysSimple.jsx")
const { RELAYS_WORDS: W, HEALTH_WORDS: H } = await import("../src/screens/settings/relays-draft.js")
const { setRowJob } = await import("../src/screens/settings/relays-draft.js")

const row = (url, read = true, write = true) => ({ url, read, write })

test("the recommended set is primal + btcforplebs, for a new account's list (both jobs) and message inbox", () => {
  assert.deepEqual(RECOMMENDED_RELAYS, ["wss://relay.primal.net", "wss://relay.btcforplebs.com"])
  assert.deepEqual(NEW_ACCOUNT_RELAYS, RECOMMENDED_RELAYS)
  for (const u of [...RECOMMENDED_RELAYS, ...NEW_ACCOUNT_RELAYS]) assert.ok(!/damus|nos\.lol/.test(u), u)
  const evs = newAccountTemplates({ follows: [] })
  assert.deepEqual(evs.find(e => e.kind === 10002).tags, [["r", "wss://relay.primal.net"], ["r", "wss://relay.btcforplebs.com"]])
  assert.deepEqual(evs.find(e => e.kind === 10050).tags, [["relay", "wss://relay.primal.net"], ["relay", "wss://relay.btcforplebs.com"]])
  assert.deepEqual(publishRelays([], "vault.example.com").network, RECOMMENDED_RELAYS, "no write relay at all: the recommended set")
})

test("warnings: the approved words, worst first; nothing said about messages until that list is loaded", () => {
  assert.deepEqual(relayWarnings([], 0).map(w => w.text), [RELAY_WARNINGS.noPosts, RELAY_WARNINGS.noMentions, RELAY_WARNINGS.noMessages])
  assert.deepEqual(relayWarnings([row("wss://a.example")], 1).map(w => w.id), ["oneMentions", "oneMessages"])
  assert.deepEqual(relayWarnings([row("wss://a.example"), row("wss://b.example")], 2), [])
  assert.deepEqual(relayWarnings([row("wss://a.example"), row("wss://b.example")], null), [])
  const five = ["a", "b", "c", "d", "e"].map(x => row(`wss://${x}.example`, false, true))
  assert.deepEqual(relayWarnings(five, 2).map(w => w.id), ["noMentions", "manyPosts"])
  assert.equal(RELAY_WARNINGS.manyPosts, "More than 4 relays for your posts. Other apps only check a few; 2 or 3 is plenty.")
  assert.equal(relayProblem([row("wss://a.example", true, false)]), RELAY_WARNINGS.noPosts)
})

test("Remove takes a relay out of one list; with neither job left it stays in the draft and leaves the published list", () => {
  const rows = setRowJob(setRowJob([row("wss://a.example"), row("wss://b.example")], "wss://b.example", "write", false), "wss://b.example", "read", false)
  assert.deepEqual(rows[1], row("wss://b.example", false, false))
  assert.deepEqual(relayTags(rows, { tags: [["alt", "x"]] }), [["alt", "x"], ["r", "wss://a.example"]])
  assert.deepEqual(setRowJob([row("wss://a.example")], "wss://new.example", "read", true).at(-1), row("wss://new.example", true, false), "Add in Where you read: read only")
})

test("Use recommended relays: the recommended set on and first, every other relay turned off, not deleted", () => {
  const rows = recommendedRows([row("wss://mine.example"), row("wss://Relay.Primal.net", true, false)])
  assert.deepEqual(rows, [row("wss://Relay.Primal.net"), row("wss://relay.btcforplebs.com"), row("wss://mine.example", false, false)])
  assert.ok(isRecommended("wss://relay.btcforplebs.com/") && !isRecommended("wss://relay.damus.io"))
})

// Just enough DOM for preact.
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {} }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) { n.parentNode?.removeChild(n); const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener() {}
  removeEventListener() {}
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  set textContent(v) { this.childNodes = []; if (v) this.appendChild(document.createTextNode(v)) }
}
globalThis.document = { createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n), createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }) }
const all = (n, out = []) => { out.push(n); n.childNodes.forEach(c => all(c, out)); return out }

test("the three lists say the plan's words, badge the recommended relays, strike a removed row with Undo, and offer the fix when empty", () => {
  const el = document.createElement("div")
  const saved = [row("wss://relay.primal.net"), row("wss://mine.example")]
  let rows = [row("wss://relay.primal.net"), row("wss://mine.example", true, false)], urls = [], fixed = null
  render(h(RelaysSimple, { rows, saved, urls, savedUrls: [], setRows: r => { rows = r }, setUrls: u => { urls = u }, probes: {}, locked: false, readOnly: false, onFix: f => { fixed = f } }), el)
  const text = el.textContent
  for (const w of [W.posts.title, W.posts.nostr, W.posts.footer, W.read.title, W.read.nostr, W.read.footer, W.messages.title, W.messages.nostr, W.messages.footer, W.none, W.feedLink, W.undo])
    assert.ok(text.includes(w), w)
  assert.equal((text.match(/Recommended/g) ?? []).length, 2, "primal badged in posts and read")
  const buttons = all(el).filter(n => n.localName === "button")
  const undo = buttons.find(n => n.textContent === W.undo) // mine.example left Where your posts go
  undo.l[Object.keys(undo.l)[0]]({ type: "click" })
  assert.deepEqual(rows[1], row("wss://mine.example"))
  const fix = buttons.find(n => n.textContent === H.fix)
  fix.l[Object.keys(fix.l)[0]]({ type: "click" })
  assert.equal(fixed, "messages")
  assert.ok(all(el).some(n => n.localName === "a" && (n.href ?? n.attributes.href) === "#/settings/feed"), "Where you read links to Feed's public relays switch")
  render(null, el)
})
