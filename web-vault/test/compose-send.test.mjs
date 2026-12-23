// The web composer against the iPhone's: the send countdown + Undo (PendingPostManager / PostActionPill: the same
// 0/5/10 s, default 5, the same wording; Undo leaves nothing signed or sent), Cancel's "Save this note as a draft?",
// and the compact "Replying to" strip. The real ComposeScreen is rendered with a
// counting signer and a stubbed pool; the clock is node's mock timers. Throwaway keys only: nothing is published.
import test, { mock } from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { createHash } from "node:crypto"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils" // Vite 8's own transformer
import { h, render } from "preact"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { SEND_DELAY_KEY, countdownText, sendAction, sendDelaySeconds, startCountdown, setSendDelaySeconds, sendDelayNote } from "../src/net/send-delay.js"
import { pool } from "../src/net/pool.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})

const store = m => ({ getItem: k => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) })

test("the delay is the iPhone's: 5 s by default, 0/5/10 from the same key, anything else the default", () => {
  const m = new Map()
  assert.equal(sendDelaySeconds(store(m)), 5)
  for (const [v, want] of [["0", 0], ["10", 10], ["5", 5], ["7", 5], ["", 5], ["x", 5]]) { m.set(SEND_DELAY_KEY, v); assert.equal(sendDelaySeconds(store(m)), want) }
  assert.equal(sendDelaySeconds(undefined), 5)
})

test("Settings › Send Delay writes the key the composer reads, only one of its choices, with the iPhone's footer", () => {
  const m = new Map()
  for (const s of [0, 10, 5]) { setSendDelaySeconds(s, store(m)); assert.equal(sendDelaySeconds(store(m)), s) }
  setSendDelaySeconds(0, store(m))
  setSendDelaySeconds(7, store(m))
  assert.equal(m.get(SEND_DELAY_KEY), "0", "not a choice: nothing written")
  assert.equal(sendDelayNote(0), "Posts go out as soon as you tap. There's no undo.")
  assert.equal(sendDelayNote(10), "Posts wait 10 seconds before going out, so you can undo or edit them.")
})

test("the pill's words: 'Posting in 5s', whole seconds rounded up, never 0s", () => {
  assert.equal(countdownText("newPost", 5), "Posting in 5s")
  assert.equal(countdownText("reply", 4.2), "Replying in 5s")
  assert.equal(countdownText("quote", 0.05), "Quoting in 1s")
  assert.deepEqual([null, { mode: "reply" }, { mode: "quote" }].map(sendAction), ["newPost", "reply", "quote"])
})

// A clock the test moves by hand.
function fakeClock() {
  let t = 0, fn = null
  return { now: () => t, every: f => { fn = f; return 1 }, stop: () => { fn = null }, advance: ms => { for (let i = 0; i < ms / 100; i++) { t += 100; fn?.() } }, running: () => !!fn }
}

test("the countdown ticks down, then runs onDone once; cancel before the end and onDone never runs", () => {
  const c = fakeClock(), ticks = []
  let done = 0
  startCountdown({ seconds: 5, onTick: r => ticks.push(r), onDone: () => done++, clock: c })
  c.advance(4900)
  assert.equal(done, 0)
  assert.ok(ticks.at(-1) > 0 && ticks.at(-1) <= 0.1 + 1e-9)
  c.advance(500)
  assert.equal(done, 1)
  assert.equal(c.running(), false)

  const c2 = fakeClock()
  let done2 = 0
  const h2 = startCountdown({ seconds: 5, onDone: () => done2++, clock: c2 })
  c2.advance(3000)
  assert.equal(h2.cancel(), true)
  c2.advance(10000)
  assert.equal(done2, 0)
  assert.equal(h2.cancel(), false, "a second cancel stops nothing")
})

test("Off (0 s) sends straight away, with nothing to cancel", () => {
  let done = 0
  const h = startCountdown({ seconds: 0, onDone: () => done++, clock: fakeClock() })
  assert.equal(done, 1)
  assert.equal(h.cancel(), false)
})

// ---- the real composer ----
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {}; this.on = {}
    // Properties, so preact sets them as properties (as on a real textarea) instead of attributes.
    if (localName === "textarea") { this.value = ""; this.readOnly = false }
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
  fire(name, extra = {}) { const { type, fn } = this.on[name]; fn.call(this, { type, currentTarget: this, target: this, stopPropagation() {}, preventDefault() {}, ...extra }) }
  click() { this.fire("click") }
  focus() { focusedNode = this }
  setSelectionRange() {}
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  all(pred) { return [...(pred(this) ? [this] : []), ...this.childNodes.flatMap(c => c.all?.(pred) ?? [])] }
}
let focusedNode = null
globalThis.document = {
  body: new Node(1, "body"),
  createElement: name => new Node(1, name),
  createElementNS: (_, name) => new Node(1, name),
  createTextNode: data => Object.assign(new Node(3, "#text"), { data: String(data) }),
}
globalThis.location = { hash: "#/compose", hostname: "nostrvault.app" }
let backs = 0
globalThis.history = { state: null, back: () => { backs++ } }
const local = new Map()
globalThis.localStorage = store(local)
// An in-memory IndexedDB, just what idbDrafts asks of it.
const dbs = new Map()
globalThis.indexedDB = {
  open: name => {
    const req = {}
    setTimeout(() => {
      const data = dbs.get(name) ?? new Map(); dbs.set(name, data)
      const db = { close() {}, transaction: () => {
        const tx = {}
        const s = { get: k => ({ result: data.get(k) }), put: (v, k) => { data.set(k, v); return {} }, delete: k => { data.delete(k); return {} } }
        tx.objectStore = () => s
        setTimeout(() => tx.oncomplete?.())
        return tx
      } }
      req.result = db; req.onsuccess?.()
    })
    return req
  },
}
const { ComposeScreen, replySnippet, reachedRelay, threadPeople } = await import("../src/screens/ComposeScreen.jsx")
// Preact runs effects after a paint timer (~35 ms without requestAnimationFrame); setTimeout isn't mocked.
const flush = async () => { for (let i = 0; i < 3; i++) { await new Promise(r => setTimeout(r, 50)); await new Promise(r => setImmediate(r)) } }

let relayAnswer = () => Promise.resolve("ok")
/** `gate`: a promise the signer waits for before it signs (a slow bunker). */
async function composer(props = {}, { sk = generateSecretKey(), parent = null, refuse = false, gate = null } = {}) {
  const pubkey = getPublicKey(sk)
  const asked = [], signed = [], stored = [], published = []
  const ctx = {
    session: { pubkey },
    signer: { method: "nip07", signEvent: async t => { asked.push(t); await gate; if (refuse) throw new Error("User rejected"); const e = finalizeEvent(t, sk); signed.push(e); return e } },
    vault: { outbox: { event: async e => { stored.push(e); return { ok: true } }, query: async () => [] },
      feed: { query: async f => (parent && f.ids?.includes(parent.id) ? [parent] : []) } },
    account: { relays: { write: ["wss://relay.example"], read: [] } },
  }
  pool.publish = (urls, e) => { published.push({ urls, e }); return urls.map(() => relayAnswer()) }
  // Nothing reaches the network: the reply strip asks for the author's profile.
  pool.querySync = async () => []
  const root = new Node(1, "div")
  render(h(ComposeScreen, { ctx, ...props }), root)
  await flush()
  const box = root.all(n => n.localName === "textarea")[0]
  const type = async t => { box.value = t; box.fire("input"); await flush() }
  const button = label => root.all(n => n.localName === "button" && n.textContent === label)[0]
  return { root, asked, signed, stored, published, type, button, text: () => root.textContent, box, unmount: () => render(null, root) }
}

test("Post waits 5 s with 'Posting in 5s' and Undo; nothing is signed or sent until it ends, then once", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => mock.timers.reset())
  local.clear()
  const c = await composer()
  await c.type("ted send-delay probe")
  c.button("Post").click(); await flush()
  assert.match(c.text(), /Posting in 5s/)
  assert.ok(c.button("Undo"))
  assert.equal(c.box.readOnly, true, "the note can't change under the countdown")
  mock.timers.tick(2600); await flush()
  assert.match(c.text(), /Posting in 3s/)
  mock.timers.tick(2300); await flush()
  assert.equal(c.signed.length, 0, "nothing signed during the countdown")
  assert.equal(c.published.length, 0)
  mock.timers.tick(200); await flush()
  assert.equal(c.signed.length, 1)
  assert.equal(c.signed[0].content, "ted send-delay probe")
  assert.equal(c.stored.length, 1)
  assert.equal(c.published.length, 1)
  assert.doesNotMatch(c.text(), /Posting in/)
  assert.equal(c.button("Undo"), undefined)
  c.unmount()
})

test("Undo: nothing signed, nothing sent, the note stays in the box, and it says so", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => mock.timers.reset())
  local.clear()
  const c = await composer()
  await c.type("ted undo probe")
  c.button("Post").click(); await flush()
  mock.timers.tick(3000); await flush()
  c.button("Undo").click(); await flush()
  mock.timers.tick(20000); await flush()
  assert.equal(c.signed.length, 0)
  assert.equal(c.published.length, 0)
  assert.equal(c.stored.length, 0)
  assert.equal(c.box.value, "ted undo probe")
  assert.equal(c.box.readOnly, false)
  assert.match(c.text(), /Not sent\. Nothing was signed/)
  c.unmount()
})

test("leaving the composer mid-countdown sends nothing", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => mock.timers.reset())
  local.clear()
  const c = await composer()
  await c.type("ted leave probe")
  c.button("Post").click(); await flush()
  c.unmount()
  mock.timers.tick(20000); await flush()
  assert.equal(c.signed.length, 0)
  assert.equal(c.published.length, 0)
})

test("Send Delay Off: posts at once with no pill; 10 s: 'Posting in 10s'", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => mock.timers.reset())
  local.clear(); local.set(SEND_DELAY_KEY, "0")
  const c = await composer()
  await c.type("ted off probe")
  c.button("Post").click(); await flush()
  assert.doesNotMatch(c.text(), /Posting in/)
  assert.equal(c.signed.length, 1)
  c.unmount()
  local.set(SEND_DELAY_KEY, "10")
  const d = await composer()
  await d.type("ted ten probe")
  d.button("Post").click(); await flush()
  assert.match(d.text(), /Posting in 10s/)
  d.button("Undo").click(); await flush()
  d.unmount()
})

test("Cancel on an empty box just closes; with a note it asks 'Save this note as a draft?'", async () => {
  local.clear(); backs = 0
  const c = await composer()
  c.button("Cancel").click(); await flush()
  assert.equal(backs, 1)
  assert.doesNotMatch(c.text(), /Save this note as a draft\?/)
  await c.type("ted cancel probe")
  c.button("Cancel").click(); await flush()
  assert.equal(backs, 1, "not closed yet: it asks first")
  assert.match(c.text(), /Save this note as a draft\?/)
  assert.ok(c.button("Save Draft") && c.button("Discard"))
  c.unmount()
})

test("Save Draft closes and keeps the draft; Discard deletes it and closes", async () => {
  local.clear(); backs = 0
  const c = await composer()
  await c.type("ted keep probe")
  c.button("Cancel").click(); await flush()
  c.button("Save Draft").click(); await flush()
  assert.equal(backs, 1)
  const drafts = [...dbs.values()].at(-1)
  assert.equal(drafts.get("new")?.text, "ted keep probe")
  c.unmount()

  const d = await composer()
  await d.type("ted discard probe")
  d.button("Cancel").click(); await flush()
  d.button("Discard").click(); await flush()
  assert.equal(backs, 2)
  assert.equal([...dbs.values()].at(-1).has("new"), false, "the draft is gone")
  assert.equal(d.box.value, "")
  d.unmount()
})

test("Cancel during the countdown stops it: nothing is signed or sent", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => mock.timers.reset())
  local.clear()
  const c = await composer()
  await c.type("ted cancel-countdown probe")
  c.button("Post").click(); await flush()
  c.button("Cancel").click(); await flush()
  mock.timers.tick(20000); await flush()
  assert.equal(c.signed.length, 0)
  assert.equal(c.published.length, 0)
  c.unmount()
})

test("the reply strip's text drops media links and nostr: references, on one line", () => {
  assert.equal(replySnippet("Look at this\nhttps://x.example/a.jpg\nnostr:nevent1abc and more"), "Look at this and more")
  assert.equal(replySnippet("https://x.example/a.jpg"), "")
})

// After a send, as the iPhone's sheet does: closed back to the page it came from, or Done when there's none.
async function sendOff(t, props) {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => { mock.timers.reset(); history.state = null; relayAnswer = () => Promise.resolve("ok") })
  local.clear(); local.set(SEND_DELAY_KEY, "0"); backs = 0
  const c = await composer(props)
  await c.type("tory close probe")
  c.button(props?.fixed ? "Reply" : "Post").click(); await flush()
  return c
}

test("a sent note closes the composer back to the page it was opened from", async t => {
  history.state = { nvDepth: 2 }
  const c = await sendOff(t)
  assert.equal(c.published.length, 1)
  assert.equal(backs, 1, "went back once")
  assert.equal(c.button("Done"), undefined)
  c.unmount()
})

test("opened as the first page: the note sends, nothing goes back, and Done shows", async t => {
  history.state = { nvDepth: 0 }
  const c = await sendOff(t)
  assert.equal(c.published.length, 1)
  assert.equal(backs, 0)
  assert.ok(c.button("Done"))
  assert.match(c.text(), /✓ Sent to \d+ of \d+ relays/)
  c.unmount()
})

test("a note no relay took stays open with its errors", async t => {
  history.state = { nvDepth: 2 }
  relayAnswer = () => Promise.reject(new Error("blocked: test"))
  const c = await sendOff(t)
  assert.equal(backs, 0)
  assert.equal(c.button("Done"), undefined)
  assert.match(c.text(), /No relay took it/)
  c.unmount()
})

test("only a relay other than this machine's own counts as sent", () => {
  assert.equal(reachedRelay({ relays: [{ url: "ws://127.0.0.1", local: true, ok: true }, { url: "wss://a", ok: false }] }), false)
  assert.equal(reachedRelay({ relays: [{ url: "wss://a", ok: true }] }), true)
  assert.equal(reachedRelay(null), false)
})

test("opened from Reply, the box has the focus at once; the reply box under a thread doesn't take it", async () => {
  local.clear(); focusedNode = null
  const c = await composer()
  assert.equal(focusedNode, c.box, "the cursor is in the box, so the phone's keyboard comes up")
  c.unmount()
  focusedNode = null
  const d = await composer({ inline: true })
  assert.notEqual(focusedNode, d.box)
  d.unmount()
})

// ---- after a post: nothing of it is left for the next one (Logen, 2026-11-05: a note went out with the last one's photo)

const draftsOf = pk => dbs.get(`haven:${pk}:drafts`)
const photo = n => ({ url: `https://media.example/${"ab".repeat(31)}${n}${n}.jpg`, sha256: `${"ab".repeat(31)}${n}${n}`, mime: "image/jpeg", size: 1000 })

/** Posts `words` with a saved photo in `key`'s draft; `leaveAtOnce` unmounts as soon as the relay is asked, as the
 *  route change does when the composer closes. -> the composer and the account's key */
async function postWithPhoto(t, { key = "new", props = {}, parent = null, words = "first post with a photo", leaveAtOnce = false } = {}) {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => { mock.timers.reset(); history.state = null; relayAnswer = () => Promise.resolve("ok") })
  local.clear(); local.set(SEND_DELAY_KEY, "0"); backs = 0; history.state = { nvDepth: 2 }
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  dbs.set(`haven:${pk}:drafts`, new Map([[key, { text: words, mentions: {}, photos: [photo(1)] }]]))
  const c = await composer(props, { sk, parent })
  assert.equal(c.box.value, words, "the saved draft is in the box")
  assert.match(c.text(), /1 of \d+/, "with its photo")
  c.button(props.fixed ? "Reply" : target(key) === "quote" ? "Post" : target(key) === "reply" ? "Reply" : "Post").click()
  if (leaveAtOnce) { for (let i = 0; i < 20 && !c.published.length; i++) await new Promise(r => setImmediate(r)); c.unmount() }
  await flush()
  return { c, sk, pk }
}
const target = key => key.split(":")[0]

for (const [name, key, props, hash] of [
  ["a new note", "new", {}, "#/compose"],
  ["a reply", "reply:R", {}, "#/compose?reply=R"],
  ["a quote", "quote:R", {}, "#/compose?quote=R"],
]) {
  test(`${name}: once sent, the text, the attachment and the saved draft are gone, even when the composer closes at once`, async t => {
    const psk = generateSecretKey()
    const parent = finalizeEvent({ kind: 1, created_at: 1_700_000_000, tags: [], content: "the note answered" }, psk)
    const k = key.replace("R", parent.id)
    location.hash = hash.replace("R", parent.id)
    t.after(() => { location.hash = "#/compose" })
    const { c, sk, pk } = await postWithPhoto(t, { key: k, props, parent: key === "new" ? null : parent, leaveAtOnce: true })
    assert.equal(c.published.length, 1)
    assert.ok(c.published[0].e.content.includes(photo(1).url), "the photo went with this post")
    assert.equal(draftsOf(pk).has(k), false, "the saved draft is deleted")
    // The next composer for the same thing starts empty: no old text, no old photo.
    const next = await composer(props, { sk, parent: key === "new" ? null : parent })
    assert.equal(next.box.value, "")
    assert.doesNotMatch(next.text(), /\d+ of \d+(?! relays)/)
    await next.type("second post")
    next.button(target(k) === "reply" ? "Reply" : "Post").click(); await flush()
    assert.equal(next.published.length, 1)
    assert.ok(!next.published[0].e.content.includes(photo(1).url), "the next post carries no old photo")
    assert.ok(!next.published[0].e.tags.some(t => t[0] === "imeta"))
    next.unmount()
  })
}

test("the reply box under a thread empties after a reply and keeps saving the next one", async t => {
  const psk = generateSecretKey()
  const parent = finalizeEvent({ kind: 1, created_at: 1_700_000_000, tags: [], content: "thread root" }, psk)
  const key = `reply:${parent.id}`
  const { c, pk } = await postWithPhoto(t, { key, props: { fixed: { mode: "reply", id: parent.id }, inline: true }, parent })
  assert.equal(c.published.length, 1)
  assert.equal(c.box.value, "")
  assert.doesNotMatch(c.text(), /\d+ of \d+(?! relays)/)
  assert.equal(draftsOf(pk).has(key), false)
  await c.type("a second reply, not sent yet")
  assert.equal(draftsOf(pk).get(key)?.text, "a second reply, not sent yet", "drafts save again")
  c.unmount()
})

test("a note no relay took keeps its text, its attachment and its draft", async t => {
  relayAnswer = () => Promise.reject(new Error("blocked: test"))
  const { c, pk } = await postWithPhoto(t)
  assert.equal(c.published.length, 1)
  assert.equal(c.box.value, "first post with a photo")
  assert.match(c.text(), /1 of \d+/)
  assert.match(c.text(), /Your text and attachments are still here/)
  assert.equal(draftsOf(pk).get("new")?.photos?.length, 1)
  assert.equal(backs, 0)
  c.unmount()
})

test("a send that fails (the signer refused) keeps the text and attachment", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => mock.timers.reset())
  local.clear(); local.set(SEND_DELAY_KEY, "0")
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  dbs.set(`haven:${pk}:drafts`, new Map([["new", { text: "keep me", mentions: {}, photos: [photo(2)] }]]))
  const c = await composer({}, { sk, refuse: true })
  c.button("Post").click(); await flush()
  assert.equal(c.box.value, "keep me")
  assert.match(c.text(), /User rejected/)
  assert.match(c.text(), /1 of \d+/)
  assert.equal(draftsOf(pk).get("new")?.text, "keep me")
  assert.equal(c.published.length, 0)
  c.unmount()
})

// Articles and polls: the same rule, through their own forms.
for (const [kind, key, saved, fieldOf] of [
  ["an article", "article", { title: "My article", summary: "", body: "Body text #nostr", cover: photo(3) }, d => d.body],
  ["a poll", "poll", { question: "Pick one?", options: ["Red", "Blue"], multiple: false, closing: "day" }, d => d.question],
]) {
  for (const took of [true, false]) {
    test(`${kind}: ${took ? "once sent, the form and its saved draft are cleared" : "no relay took it: the form and its draft stay"}`, async t => {
      local.clear(); history.state = { nvDepth: 2 }
      location.hash = `#/compose?type=${key}`
      t.after(() => { location.hash = "#/compose"; relayAnswer = () => Promise.resolve("ok") })
      if (!took) relayAnswer = () => Promise.reject(new Error("blocked: test"))
      const sk = generateSecretKey(), pk = getPublicKey(sk)
      dbs.set(`haven:${pk}:drafts`, new Map([[key, saved]]))
      const c = await composer({}, { sk })
      const field = c.root.all(n => (n.localName === "input" || n.localName === "textarea") && n.value === fieldOf(saved))[0]
      assert.ok(field, "the saved draft is in the form")
      c.root.all(n => n.localName === "form")[0].fire("submit"); await flush()
      assert.equal(c.published.length, 1)
      if (took) {
        assert.equal(draftsOf(pk).has(key), false, "the draft is deleted")
        assert.equal(c.root.all(n => (n.localName === "input" || n.localName === "textarea") && n.value === fieldOf(saved)).length, 0, "the form is empty")
        c.unmount()
        const next = await composer({}, { sk })
        assert.equal(next.root.all(n => (n.localName === "input" || n.localName === "textarea") && n.value === fieldOf(saved)).length, 0, "and opens empty next time")
        next.unmount()
      } else {
        assert.equal(fieldOf(draftsOf(pk).get(key) ?? {}), fieldOf(saved), "the draft is kept")
        assert.ok(c.root.all(n => (n.localName === "input" || n.localName === "textarea") && n.value === fieldOf(saved)).length, "the form keeps it")
        assert.match(c.text(), /still here: try again/)
        c.unmount()
      }
    })
  }
}

test("#7: Post again after no relay took it sends that same note, not a second one", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => { mock.timers.reset(); relayAnswer = () => Promise.resolve("ok"); history.state = null })
  local.clear(); local.set(SEND_DELAY_KEY, "0"); backs = 0; history.state = { nvDepth: 2 }
  relayAnswer = () => Promise.reject(new Error("blocked: test"))
  const c = await composer()
  await c.type("try me twice")
  c.button("Post").click(); await flush()
  assert.match(c.text(), /No relay took it/)
  relayAnswer = () => Promise.resolve("ok")
  c.button("Post").click(); await flush()
  assert.equal(c.signed.length, 1, "signed once")
  assert.equal(c.stored.length, 1, "one copy in the vault")
  assert.equal(c.published.length, 2)
  assert.equal(c.published[0].e.id, c.published[1].e.id, "the same note went out again")
  assert.equal(backs, 1, "sent: the composer closes")
  c.unmount()
})

test("#7: an edited note after a failed send is a new note", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => { mock.timers.reset(); relayAnswer = () => Promise.resolve("ok"); history.state = null })
  local.clear(); local.set(SEND_DELAY_KEY, "0"); backs = 0; history.state = { nvDepth: 2 }
  relayAnswer = () => Promise.reject(new Error("blocked: test"))
  const c = await composer()
  await c.type("first words")
  c.button("Post").click(); await flush()
  relayAnswer = () => Promise.resolve("ok")
  await c.type("first words, edited")
  c.button("Post").click(); await flush()
  assert.equal(c.signed.length, 2)
  assert.notEqual(c.published[0].e.id, c.published[1].e.id)
  c.unmount()
})

test("mentions offer the thread's people first: the replied-to author and its p tags, each once", () => {
  const a = "a".repeat(64), b = "b".repeat(64)
  assert.deepEqual(threadPeople({ pubkey: a, tags: [["p", b], ["p", a], ["p", "nothex"], ["e", b]] }), [a, b])
  assert.deepEqual(threadPeople(null), [])
  assert.match(readFileSync(new URL("../src/screens/ComposeScreen.jsx", import.meta.url), "utf8"), /thread=\{threadPeople\(parent\)\}/)
})

// ---- W1: what's posted is what the composer shows when the countdown ends (web bug hunt 2026-12-22, #1, #6, #7)

const byClass = (c, name) => c.root.all(n => (n.attributes?.class ?? n.className ?? "").split(" ").includes(name))
/** The composer with a saved draft of `words` and photos `ns`, and the countdown's clock mocked. */
async function withPhotos(t, ns, words = "words stay", opts = {}) {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => { mock.timers.reset(); history.state = null })
  local.clear(); backs = 0; history.state = { nvDepth: 2 }
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  dbs.set(`haven:${pk}:drafts`, new Map([["new", { text: words, mentions: {}, photos: ns.map(photo) }]]))
  const c = await composer({}, { sk, ...opts })
  assert.equal(byClass(c, "compose-photo-remove").length, ns.length)
  return { c, pk }
}

test("W1 #1: a photo taken off during the countdown isn't posted; the ones left are", async t => {
  const { c } = await withPhotos(t, [1, 2])
  c.button("Post").click(); await flush()
  mock.timers.tick(2000); await flush()
  byClass(c, "compose-photo-remove")[0].click(); await flush()
  assert.equal(byClass(c, "compose-photo-remove").length, 1, "one tile left")
  mock.timers.tick(4000); await flush()
  assert.equal(c.published.length, 1)
  const e = c.published[0].e
  assert.ok(!e.content.includes(photo(1).url), "the one taken off isn't in the note")
  assert.ok(e.content.includes(photo(2).url))
  assert.deepEqual(e.tags.filter(x => x[0] === "imeta").map(x => x[1]), [`url ${photo(2).url}`])
  c.unmount()
})

test("W1 #1: the only photo taken off during the countdown posts nothing", async t => {
  const { c } = await withPhotos(t, [1], "")
  c.button("Post").click(); await flush()
  byClass(c, "compose-photo-remove")[0].click(); await flush()
  mock.timers.tick(6000); await flush()
  assert.equal(c.asked.length, 0)
  assert.match(c.text(), /There's nothing to post yet/)
  c.unmount()
})

test("W1 #1: once the signer has the note its photos can't be taken off, so the tray shows what's going out", async t => {
  let sign
  const { c } = await withPhotos(t, [1], "words stay", { gate: new Promise(r => { sign = r }) })
  c.button("Post").click(); await flush()
  mock.timers.tick(6000); await flush()
  assert.equal(c.asked.length, 1, "the signer has it")
  byClass(c, "compose-photo-remove")[0].click(); await flush()
  assert.equal(byClass(c, "compose-photo-remove").length, 1, "the tile stays")
  sign(); await flush()
  assert.ok(c.published[0].e.content.includes(photo(1).url))
  c.unmount()
})

test("W1 #1: opening another reply during the countdown stops it, and never posts that reply's text", async t => {
  const { c, pk } = await withPhotos(t, [], "for the first page")
  dbs.get(`haven:${pk}:drafts`).set(`reply:${"ab".repeat(32)}`, { text: "a reply being written", mentions: {}, photos: [] })
  t.after(() => { location.hash = "#/compose" })
  c.button("Post").click(); await flush()
  location.hash = `#/compose?reply=${"ab".repeat(32)}`
  mock.timers.tick(1000); await flush() // the pill's tick draws the composer again, now for the reply
  mock.timers.tick(9000); await flush()
  assert.equal(c.asked.length, 0)
  assert.equal(dbs.get(`haven:${pk}:drafts`).get("new")?.text, "for the first page", "still a draft")
  c.unmount()
})

test("W1 #6: Discard while the signer still has the note: approved later, it isn't stored or posted, and no page moves", async t => {
  let sign
  const { c, pk } = await withPhotos(t, [1], "throw me away", { gate: new Promise(r => { sign = r }) })
  c.button("Post").click(); await flush()
  mock.timers.tick(6000); await flush()
  assert.equal(c.asked.length, 1, "waiting for the signer")
  c.button("Cancel").click(); await flush()
  c.button("Discard").click(); await flush()
  assert.equal(backs, 1, "closed once")
  c.unmount()
  sign(); await flush()
  assert.equal(c.stored.length, 0)
  assert.equal(c.published.length, 0)
  assert.equal(backs, 1, "and not thrown back another page")
  assert.equal(draftsOf(pk).has("new"), false)
})

test("W1 #6: Save Draft while the signer still has the note keeps the draft and doesn't post it", async t => {
  let sign
  const { c, pk } = await withPhotos(t, [1], "keep me for later", { gate: new Promise(r => { sign = r }) })
  c.button("Post").click(); await flush()
  mock.timers.tick(6000); await flush()
  c.button("Cancel").click(); await flush()
  c.button("Save Draft").click(); await flush()
  c.unmount()
  sign(); await flush()
  assert.equal(c.published.length, 0)
  assert.equal(draftsOf(pk).get("new")?.text, "keep me for later")
  assert.equal(backs, 1)
})

test("W1 #6: a composer left by the browser's Back while its note goes out doesn't move the page again", async t => {
  let sign
  const { c } = await withPhotos(t, [], "still going", { gate: new Promise(r => { sign = r }) })
  c.button("Post").click(); await flush()
  mock.timers.tick(6000); await flush()
  c.unmount()
  sign(); await flush()
  assert.equal(c.published.length, 1, "nobody discarded it")
  assert.equal(backs, 0)
})

/** Drops a picture on the composer; its upload ends when `answer(ok)` is called. */
function dropPicture(t, c, byte = 7) {
  const raf = globalThis.requestAnimationFrame
  globalThis.requestAnimationFrame = () => 0 // where the caret goes isn't looked at here
  t.after(() => { globalThis.requestAnimationFrame = raf })
  const saved = { x: globalThis.XMLHttpRequest, f: globalThis.fetch, o: URL.createObjectURL, v: URL.revokeObjectURL }
  t.after(() => { globalThis.XMLHttpRequest = saved.x; globalThis.fetch = saved.f; URL.createObjectURL = saved.o; URL.revokeObjectURL = saved.v })
  const bytes = new Uint8Array([byte]), hex = createHash("sha256").update(bytes).digest("hex"), url = `https://media.example/${hex}.png`
  let answer
  const answered = new Promise(r => { answer = r })
  URL.createObjectURL = () => "blob:local"; URL.revokeObjectURL = () => {}
  globalThis.fetch = async () => ({ ok: true, status: 200, headers: { get: () => null }, json: async () => ({}) }) // the pre-check
  globalThis.XMLHttpRequest = class {
    constructor() { this.upload = {} }
    open() {}
    setRequestHeader() {}
    getResponseHeader() { return null }
    abort() { this.onabort?.() }
    send() { answered.then(ok => { this.status = ok ? 200 : 413; this.responseText = JSON.stringify({ url, sha256: hex, type: "image/png" }); this.onload() }) }
  }
  byClass(c, "compose-area")[0].fire("drop", { dataTransfer: { files: [new File([bytes], "a.png", { type: "image/png" })] } })
  return { url, answer }
}

for (const early of [true, false]) {
  test(`W1 #7: a photo added during the countdown is in the post, its upload ending ${early ? "before" : "after"} it`, async t => {
    const { c } = await withPhotos(t, [1])
    c.button("Post").click(); await flush()
    mock.timers.tick(2000); await flush()
    const { url, answer } = dropPicture(t, c); await flush()
    assert.equal(byClass(c, "compose-photo-remove").length, 2, "it shows in the tray")
    if (early) { answer(true); await flush() }
    mock.timers.tick(4000); await flush()
    if (!early) {
      assert.equal(notesOf(c.asked), 0, "the post waits for the upload")
      answer(true); await flush()
    }
    assert.equal(c.published.length, 1, "sent once, with no second countdown")
    assert.ok(c.published[0].e.content.includes(url))
    assert.ok(c.published[0].e.content.includes(photo(1).url))
    c.unmount()
  })
}
const notesOf = list => list.filter(x => x.kind === 1).length

test("W1 #7: a photo added during the countdown that doesn't upload stops the post, with everything still there", async t => {
  const { c } = await withPhotos(t, [1])
  c.button("Post").click(); await flush()
  const { answer } = dropPicture(t, c); await flush()
  mock.timers.tick(6000); await flush()
  answer(false); await flush()
  assert.equal(c.published.length, 0)
  assert.match(c.text(), /A photo didn't upload\. Retry it or remove it, then post\./)
  assert.equal(c.box.value.startsWith("words stay"), true)
  assert.equal(byClass(c, "compose-photo-remove").length, 2)
  c.unmount()
})

test("W1 #7: a photo dropped once the signer has the note isn't taken, and it says so", async t => {
  let sign
  const { c } = await withPhotos(t, [], "already going", { gate: new Promise(r => { sign = r }) })
  c.button("Post").click(); await flush()
  mock.timers.tick(6000); await flush()
  dropPicture(t, c); await flush()
  assert.equal(byClass(c, "compose-photo-remove").length, 0)
  assert.match(c.text(), /Not added: your note is already going out\./)
  sign(); await flush()
  assert.equal(c.published.length, 1)
  c.unmount()
})
