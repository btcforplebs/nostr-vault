// W-O10 (RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3-4): each relay row's dot, status line and Signed in
// badge, the "N of M relays online" row, the relay page's Status / Sign-in / Jobs / Log in the plan's words, the
// relay page's address, and the profile menu's App / Mesh / Relay settings rows. Nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { h, render } from "preact"
import { STATUS_WORDS as W, rowStatus, onlineSummary, signInLine, logLines, logText, relayPageHash, relayFromHash } from "../src/net/relay-row-status.js"
import * as book from "../src/net/relay-status.js"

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
const { RelayStatusPage, PAGE_WORDS: P } = await import("../src/screens/RelayStatusPage.jsx")

const live = patch => ({ ...book.getRelayStatus("wss://x.example"), ...patch })

test("a row's line: online with its speed, slow over 500 ms, not answering with the reason, off, never dialed", () => {
  assert.deepEqual(rowStatus({ probe: { ms: 120 } }), { tone: "ok", text: "Online · 120 ms", online: true, badge: null })
  assert.deepEqual(rowStatus({ probe: { ms: 720 } }), { tone: "slow", text: "Slow · 720 ms", online: true, badge: null })
  assert.deepEqual(rowStatus({ probe: { why: "not answering" } }), { tone: "down", text: "Not answering", online: false, badge: null })
  assert.equal(rowStatus({ probe: { why: "refused (HTTP 403)" } }).text, "Not answering · refused (HTTP 403)")
  assert.equal(rowStatus({ on: false, probe: { ms: 90 } }).tone, "off")
  assert.equal(rowStatus({ probe: { why: "on your Never Connect list, so it isn't checked", skipped: true } }).tone, "skipped")
  assert.deepEqual(rowStatus({}), { tone: "probing", text: "…", online: null, badge: null })
  assert.equal(rowStatus({ live: live({ state: "connecting" }) }).text, W.connecting)
})

test("a live socket beats the page's probe; sign-in shows as a badge or a line", () => {
  assert.deepEqual(rowStatus({ probe: { why: "not answering" }, live: live({ state: "online", speedMs: 80 }) }), { tone: "ok", text: "Online · 80 ms", online: true, badge: null })
  assert.deepEqual(rowStatus({ probe: { ms: 100 }, live: live({ signIn: "signed-in" }) }), { tone: "ok", text: "Online · 100 ms", online: true, badge: "Signed in" })
  assert.equal(rowStatus({ probe: { ms: 100 }, live: live({ signIn: "asked" }) }).text, "Asks to sign in")
  assert.equal(rowStatus({ probe: { ms: 100 }, live: live({ signIn: "declined" }) }).text, "Asks to sign in")
  assert.equal(rowStatus({ probe: { ms: 100 }, live: live({ signIn: "refused" }) }).text, "Sign-in refused")
  // A relay that isn't answering says so, not that it wanted a sign-in.
  assert.equal(rowStatus({ probe: { why: "not answering" }, live: live({ signIn: "asked" }) }).text, "Not answering")
})

test("N of M relays online: switched-off and never-dialed relays don't count; grey while one is still checked", () => {
  const ok = rowStatus({ probe: { ms: 1 } }), down = rowStatus({ probe: { why: "not answering" } })
  const off = rowStatus({ on: false }), wait = rowStatus({})
  assert.deepEqual(onlineSummary([ok, ok, off]), { n: 2, m: 2, text: "2 of 2 relays online", tone: "ok" })
  assert.deepEqual(onlineSummary([ok, down]), { n: 1, m: 2, text: "1 of 2 relays online", tone: "slow" })
  assert.equal(onlineSummary([down, down]).tone, "down")
  assert.equal(onlineSummary([ok, wait]).tone, "probing")
  assert.equal(onlineSummary([off]), null)
})

test("the sign-in line and the log, newest first, a repeat counted", () => {
  assert.equal(signInLine(live({})).text, "Not asked")
  assert.equal(signInLine(live({ signIn: "signed-in" })).text, "Signed in")
  assert.equal(signInLine(live({ signIn: "refused", lastError: "restricted: paid relay" })).text, "Sign-in refused: restricted: paid relay")
  const log = [{ at: 1, text: "Connected", n: 1 }, { at: 2, text: "Notice: slow down", n: 3 }]
  assert.deepEqual(logLines(log, t => `t${t}`), ["t2 Notice: slow down (×3)", "t1 Connected"])
  assert.equal(logText("wss://x.example", log, t => `t${t}`), "wss://x.example\nt2 Notice: slow down (×3)\nt1 Connected")
})

test("the relay page's address goes there and back, and other Settings pages open no relay", () => {
  const url = "wss://relay.example.com/sub?x=1"
  assert.equal(relayFromHash(relayPageHash(url)), url)
  assert.equal(relayFromHash("#/settings/relays"), "")
  assert.equal(relayFromHash("#/settings/relay-access"), "")
  assert.equal(relayFromHash("#/settings/relays/%E0%A4%A"), "", "a broken address opens nothing")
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

test("the three lists: each row a dot, a line, a Signed in badge and a link to its page; a relay shows in each list it's in", () => {
  book.resetRelayStatus()
  book.relaySignIn("wss://relay.primal.net", "signed-in")
  const el = document.createElement("div")
  const rows = [{ url: "wss://relay.primal.net", read: true, write: true }, { url: "wss://down.example", read: true, write: false }]
  const urls = ["wss://relay.primal.net"]
  render(h(RelaysSimple, { rows, saved: rows, urls, savedUrls: urls, setRows: () => {}, setUrls: () => {},
    probes: { "wss://relay.primal.net": { ms: 120 }, "wss://down.example": { why: "not answering" } }, locked: false, readOnly: true }), el)
  const text = el.textContent
  for (const w of ["Online · 120 ms", "Not answering", "Signed in"]) assert.ok(text.includes(w), w)
  const links = all(el).filter(n => n.localName === "a" && /relays\//.test(n.href ?? n.attributes.href)).map(n => n.href ?? n.attributes.href)
  assert.deepEqual(links, [relayPageHash(rows[0].url), relayPageHash(rows[0].url), relayPageHash(rows[1].url), relayPageHash(rows[0].url)], "posts, read (both), messages")
  render(null, el)
})

test("the relay page: Status, Sign-in, Use it for (three lists), Log with Copy log and Check now, in the plan's words", () => {
  book.resetRelayStatus()
  const url = "wss://paid.example"
  book.relayConnected(url, 90)
  book.relayClosedReq(url, "auth-required: pay first")
  const el = document.createElement("div")
  let checked = 0
  const jobs = []
  render(h(RelayStatusPage, { url, row: { url, read: true, write: false }, inMessages: true, probe: { ms: 95 }, onCheck: () => checked++, setJob: (j, on) => jobs.push([j, on]), onRemove: () => {} }), el)
  const text = el.textContent
  for (const w of [W.status, W.signIn, P.useFor, W.log, W.copy, W.check, P.speed, W.signInFooter, "Asks to sign in", "95 ms", P.posts, P.read, P.messages, P.useForFooter, "Request closed: auth-required: pay first", P.remove]) assert.ok(text.includes(w), w)
  const check = all(el).find(n => n.localName === "button" && n.textContent === W.check)
  check.l[Object.keys(check.l)[0]]({ type: "click" })
  assert.equal(checked, 1)
  const switches = all(el).filter(n => n.localName === "input")
  assert.deepEqual(switches.map(n => n.checked ?? "checked" in n.attributes), [false, true, true], "posts off, read on, messages on")
  const flip = switches[2]; flip.l[Object.keys(flip.l)[0]]({ type: "change", currentTarget: { checked: false } })
  assert.deepEqual(jobs, [["messages", false]])
  render(null, el)
})

// W-O9: a bunker account is never prompted by itself. Its own relay that asked shows `Sign in now`; one tap signs in
// once, the read the relay refused is sent again, and the feed's note arrives. All in memory: no network.
test("Sign in now: shown for a bunker on its own relay that asked, one tap signs in once and the read comes through", async () => {
  const { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } = await import("nostr-tools/pure")
  const { LivePool, pool } = await import("../src/net/pool.js")
  const auth = await import("../src/net/relay-auth.js")
  const { SIGN_IN_NOW } = await import("../src/screens/RelayStatusPage.jsx")
  const sk = generateSecretKey(), me = getPublicKey(sk), OWN = "wss://own-paid.example/", OTHER = "wss://lookup-paid.example/"
  const note = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "feed" }, generateSecretKey())
  const sent = []
  class AuthSocket {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor(url) { this.url = url; this.readyState = 0; this.authed = false; setTimeout(() => { this.readyState = 1; this.onopen?.(); this.reply(["AUTH", "chal"]) }) }
    reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
    send(raw) {
      const [type, a] = JSON.parse(raw)
      sent.push(type)
      if (type === "AUTH") { const ok = verifyEvent(a) && a.pubkey === me; this.authed ||= ok; return this.reply(["OK", a.id, ok, ""]) }
      if (type === "REQ") return this.authed ? (this.reply(["EVENT", a, note]), this.reply(["EOSE", a])) : this.reply(["CLOSED", a, "auth-required: sign in"])
    }
    close() { this.readyState = 3; this.onclose?.({}) }
  }
  let signs = 0
  const signer = { signEvent: async t => { signs++; return finalizeEvent(t, sk) } }
  auth.resetRelayAuth(); book.resetRelayStatus()
  auth.setRelayAuth({ session: { method: "nip46", pubkey: me }, signer })
  auth.sawEvent(finalizeEvent({ kind: 10002, created_at: 5, tags: [["r", OWN]], content: "" }, sk))
  const p = new LivePool({ websocketImplementation: AuthSocket })
  const until = async f => { for (let i = 0; i < 150 && !f(); i++) await new Promise(r => setTimeout(r, 20)) }
  const page = (url, el) => render(h(RelayStatusPage, { url, row: null, inMessages: false, probe: { ms: 50 }, onCheck: () => {}, net: p }), el)
  const button = el => all(el).find(n => n.localName === "button" && n.textContent === SIGN_IN_NOW)
  try {
    const got = []
    const feed = p.subscribeMany([OWN, OTHER], { kinds: [1] }, { onevent: ev => got.push(ev.id) })
    await until(() => book.getRelayStatus(OWN).signIn === "asked" && book.getRelayStatus(OTHER).signIn === "asked")
    await new Promise(r => setTimeout(r, 100))
    assert.equal(signs, 0, "a bunker is not prompted by itself")

    const other = document.createElement("div")
    page(OTHER, other)
    assert.equal(button(other), undefined, "never offered on a relay outside your lists")
    render(null, other)

    const el = document.createElement("div")
    page(OWN, el)
    const b = button(el)
    assert.ok(b, "offered on your own relay")
    b.l[Object.keys(b.l)[0]]({ type: "click" })
    await until(() => got.length > 0)
    assert.deepEqual(got, [note.id], "the refused read was sent again and the note arrived")
    assert.equal(signs, 1)
    assert.equal(sent.filter(t => t === "AUTH").length, 1)
    await until(() => !button(el))
    assert.equal(button(el), undefined, "gone once signed in")
    assert.equal(book.getRelayStatus(OWN).signIn, "signed-in")
    feed.close()
    render(null, el)
  } finally { p.destroy(); pool.destroy(); auth.resetRelayAuth() }
})
