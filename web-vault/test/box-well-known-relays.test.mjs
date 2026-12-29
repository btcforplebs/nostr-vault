// Settings › Relays › "Check well-known relays" on a box: the box's engine keeps the setting, the switch shows only what
// it answered, and the page's own check (net/dm-extra-loop.js) doesn't run there. A pretend box; nothing is sent anywhere.
import test from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { h, render } from "preact"
import { verifyEvent, finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { fakeDom, tick, all, fire, button } from "./box-accounts-fake.mjs"

fakeDom()
const make = document.createElementNS
document.createElementNS = (ns, name) => Object.assign(make(ns, name), name === "input" && { checked: false, disabled: false }) // as in a browser
const root = fileURLToPath(new URL("..", import.meta.url))
const servers = []
/** The app's modules as built for a box, or for the web. mode.js reads __NV_BOX__ once, as it loads. */
async function app(box) {
  const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
  servers.push(vite)
  globalThis.__NV_BOX__ = box
  assert.equal((await vite.ssrLoadModule("/src/box/mode.js")).BOX, box)
  return vite
}
const onBox = await app(true), onWeb = await app(false)
test.after(() => Promise.all(servers.map(v => v.close())))
const { boxApi } = await onBox.ssrLoadModule("/src/box/api.js")
const { BoxWellKnownRelaysSection, NOT_FIRST } = await onBox.ssrLoadModule("/src/screens/settings/BoxWellKnownRelaysSection.jsx")

const sk = generateSecretKey(), me = getPublicKey(sk)
const RELAYS = ["wss://one.example", "wss://two.example"]

/** havend's answers (routes_well_known.go), and its rule that a signature is good once. `next`: [status, body] for the next request. */
function pretendBox() {
  const box = { on: false, ready: true, full: false, next: null, gate: null, seen: [], used: new Set() }
  const signer = { signEvent: async t => finalizeEvent(t, sk) }
  const fetchImpl = async (url, { method, headers, body }) => {
    const ev = JSON.parse(atob(headers.Authorization.replace(/^Nostr /, "")))
    assert.ok(verifyEvent(ev) && ev.tags.some(t => t[0] === "u" && t[1] === url) && ev.tags.some(t => t[0] === "method" && t[1] === method))
    assert.equal(new URL(url).pathname, "/api/box/well-known-relays")
    box.seen.push(`${method}${body ? ` ${body}` : ""}`)
    if (box.gate) await box.gate
    const say = (status, b) => new Response(JSON.stringify(b), { status })
    if (box.used.has(ev.id)) return say(401, { error: "authorization was already used" })
    box.used.add(ev.id)
    if (box.next) { const n = box.next; box.next = null; if (n instanceof Error) throw n; return say(...n) }
    const view = () => ({ on: box.on, ready: box.ready, relays: RELAYS })
    if (method === "GET") return say(200, view())
    if (!box.full) box.on = JSON.parse(body).on
    return say(200, { saved: !box.full, ...view() })
  }
  box.api = boxApi({ signer, base: "http://box.test/api/box", fetchImpl })
  box.signer = signer
  return box
}
const account = state => { const subs = new Set(); return { state, subscribe(f) { subs.add(f); return () => subs.delete(f) }, set(s) { this.state = s; for (const f of subs) f({ state: s }) } } }
async function show(t, box, { acct = account("first"), signer = box.signer } = {}) {
  const el = document.createElement("div")
  t.after(() => render(null, el))
  render(h(BoxWellKnownRelaysSection, { ctx: { signer, session: { pubkey: me }, vault: { account: acct } }, api: box.api }), el)
  await tick(90)
  const sw = () => all(el).find(n => n.localName === "input")
  return { el, sw, flip: async () => { const n = sw(); n.checked = !n.checked; fire(n, "change"); await tick(90) } }
}

test("the switch waits for the box, then reads and saves through it", async t => {
  const box = pretendBox()
  let open; box.gate = new Promise(r => { open = r })
  const { el, sw, flip } = await show(t, box)
  assert.equal(sw().disabled, true, "nothing to switch before the answer")
  assert.match(el.textContent, /Asking the box/)
  open(); box.gate = null; await tick(90)
  assert.equal(sw().disabled, false); assert.equal(sw().checked, false)
  assert.match(el.textContent, /one\.example.*two\.example/, "the box's own list")

  box.gate = new Promise(r => { open = r })
  await flip()
  assert.equal(sw().checked, false, "not on until the box says so"); assert.equal(sw().disabled, true)
  open(); box.gate = null; await tick(90)
  assert.equal(sw().checked, true); assert.equal(sw().disabled, false)
  await flip()
  assert.equal(sw().checked, false)
  assert.deepEqual(box.seen, ["GET", 'POST {"on":true}', 'POST {"on":false}'])
})

test("not saved: the switch shows how it is, and says so", async t => {
  const box = pretendBox(); box.full = true
  const { el, sw, flip } = await show(t, box)
  await flip()
  assert.equal(sw().checked, false); assert.equal(sw().disabled, false)
  assert.match(el.textContent, /couldn't save this, so it's still off/)
  box.full = false; await flip()
  assert.equal(sw().checked, true); assert.doesNotMatch(el.textContent, /couldn't save/)
})

test("each refusal in plain words, and the switch stays as it was", async t => {
  const box = pretendBox()
  const { el, sw, flip } = await show(t, box)
  for (const [status, words] of [[400, /couldn't read this change/], [401, /didn't accept this sign-in/], [403, /Only the box's first account can change this/], [409, /moving to another disk/]]) {
    box.next = [status, { error: "raw words" }]; box.seen.length = 0
    await flip()
    assert.match(el.textContent, words); assert.doesNotMatch(el.textContent, /raw words/)
    assert.equal(sw().checked, false); assert.equal(sw().disabled, false)
    assert.deepEqual(box.seen, ['POST {"on":true}'])
  }
})

test("after an answer that got lost, the box is asked how it is", async t => {
  const box = pretendBox()
  const { el, sw, flip } = await show(t, box)
  box.next = [503, { error: "x" }]; box.on = true // it was made, and the answer was too late
  await flip()
  assert.equal(sw().checked, true); assert.match(el.textContent, /isn't running yet/)
  box.next = new TypeError("Failed to fetch")
  await flip()
  assert.match(el.textContent, /The box didn't answer/); assert.doesNotMatch(el.textContent, /Failed to fetch/)
  assert.equal(sw().checked, true)
})

test("a no in the signer's window says so, and nothing else is asked", async t => {
  const box = pretendBox()
  const { el, sw, flip } = await show(t, box)
  box.signer.signEvent = async () => { throw Object.assign(new Error("You said no, so nothing was signed."), { fixed: true }) }
  box.seen.length = 0
  await flip()
  assert.match(el.textContent, /You said no/); assert.equal(sw().checked, false); assert.equal(sw().disabled, false)
  assert.deepEqual(box.seen, [])
})

test("engine off, or no telling yet: no switch, and Try again reads it", async t => {
  const box = pretendBox(); box.next = [503, { error: "x" }]
  const { el, sw } = await show(t, box)
  assert.equal(sw().disabled, true); assert.match(el.textContent, /isn't running yet/)
  box.ready = false
  await fire(button(el, "Try again"), "click"); await tick(90)
  assert.equal(sw().disabled, true); assert.match(el.textContent, /still starting/)
  box.ready = true; box.next = [200, { ready: true }]
  await fire(button(el, "Try again"), "click"); await tick(90)
  assert.equal(sw().disabled, true, "an answer without on or off is no answer")
  await fire(button(el, "Try again"), "click"); await tick(90)
  assert.equal(sw().disabled, false); assert.equal(button(el, "Try again"), undefined)
})

test("only the first account: others see why, and aren't asked to sign", async t => {
  for (const state of ["signedIn", "watchOnly", "none"]) {
    const box = pretendBox()
    const { el, sw } = await show(t, box, { acct: account(state) })
    assert.ok(el.textContent.includes(NOT_FIRST)); assert.equal(sw().disabled, true); assert.deepEqual(box.seen, [])
  }
  const box = pretendBox(), acct = account(undefined)
  const { sw } = await show(t, box, { acct })
  assert.deepEqual(box.seen, [], "not before the box says who this is")
  acct.set("first"); await tick(90)
  assert.deepEqual(box.seen, ["GET"]); assert.equal(sw().disabled, false)
  const none = await show(t, pretendBox(), { signer: { readOnly: true } })
  assert.equal(none.el.textContent, "")
})

test("the page's own check runs on the web and never on a box", async t => {
  const listened = async vite => {
    const { useExtraRelays } = await vite.ssrLoadModule("/src/components/useExtraRelays.js")
    const heard = [], el = document.createElement("div")
    document.visibilityState = "hidden" // it only listens; no check starts
    document.addEventListener = name => heard.push(name); document.removeEventListener = () => {}
    const Watch = () => { useExtraRelays({ session: { pubkey: me, method: "nip07" }, signer: { signEvent() {} }, account: { loaded: true }, vault: {} }); return null }
    render(h(Watch), el); await tick(50); render(null, el)
    return heard.includes("visibilitychange")
  }
  assert.equal(await listened(onWeb), true)
  assert.equal(await listened(onBox), false)
})
