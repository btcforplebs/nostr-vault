// Live chat and New diVine with a remote signer that is slow to answer: it is asked again, as on the iPhone, and that
// still gives one post. "Still trying your signer…" stays up after the page is left, and its Cancel sends nothing.
// The real screens and the real pill; throwaway keys, and nothing leaves this process.
import test from "node:test"
import assert from "node:assert/strict"
import { h } from "preact"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { account, mediaServer, nav } from "./support/composers.mjs"
import { draw, settle } from "./support/screen.mjs"
import { wrap } from "../src/signer/nip46.js"
import { pool } from "../src/net/pool.js"
import { stillTrying } from "../src/signer/signer-retry.js"

const { LiveChat, useLiveChat } = await import("../src/readers/LiveChat.jsx")
const { DivineCompose } = await import("../src/screens/compose/DivineCompose.jsx")
const { mountSignerRetryPill } = await import("../src/components/SignerRetryPill.jsx")
mountSignerRetryPill() // once, on the page itself, as main.jsx does
const wait = ms => new Promise(r => setTimeout(r, ms))
const until = async (what, yes) => { for (let i = 0; i < 1000; i++) { if (yes()) return; await wait(10) } assert.fail(`never: ${what}`) }
const pillShows = () => /Still trying your signer…/.test(document.body.textContent)
const pillCancel = async () => { const b = document.body.all(n => n.localName === "button" && n.textContent === "Cancel")[0], { type, fn } = b.on.click; fn.call(b, { type, currentTarget: b, target: b, stopPropagation() {} }); await settle() }

/** An account whose signer holds every post until `answer()`, which answers all it was asked, as a phone waking up does. */
function slowAccount() {
  const sk = generateSecretKey(), me = getPublicKey(sk), a = account(), held = [], sent = []
  const signEvent = t => { const sign = () => finalizeEvent(structuredClone(t), sk); return t.kind === 24242 ? Promise.resolve(sign()) : new Promise(r => held.push(() => r(sign()))) }
  const signer = wrap(Promise.resolve({ signEvent, logout: async () => {}, close() {} }), { pubkey: me, plan: { windowMs: 60_000, tryMs: 40, holdMs: 200, backoffMs: [10, 20], maxWaiting: 2 } })
  const ctx = { ...a.ctx, session: { pubkey: me, method: "nip46" }, signer, vault: { ...a.ctx.vault, inbox: a.ctx.vault.feed } }
  pool.subscribeMany = () => ({ close() {} })
  pool.publish = (urls, e) => { sent.push(e); return urls.map(() => Promise.resolve("")) }
  return { ctx, held, sent, answer: async () => { held.forEach(f => f()); await settle() }, askedAgain: () => until("asked again", () => held.length > 1 && stillTrying() && pillShows()) }
}

const host = getPublicKey(generateSecretKey())
const stream = { address: `30311:${host}:show`, author: host, host, identifier: "show", chatRelays: ["wss://chat.example"], title: "Show", previews: [] }
const line = c => c.root.all(n => n.attributes.class === "live-input" || n.className === "live-input")[0]
async function sendChat(a) {
  const c = await draw(() => h(LiveChat, { ctx: a.ctx, stream, chat: useLiveChat(a.ctx, stream) }), {})
  await c.type(line(c), "hello"); await c.fire(line(c), "keydown", { key: "Enter" })
  return c
}
async function postDivine(a, t) {
  nav.start(); mediaServer(t).take(true)
  const make = document.createElement
  document.createElement = name => {
    const n = make(name)
    if (name === "video") (Object.assign(n, { duration: 3, videoWidth: 10, videoHeight: 10 }), setTimeout(() => { n.onloadedmetadata?.(); n.onseeked?.() }))
    if (name === "canvas") Object.assign(n, { getContext: () => ({ drawImage() {} }), toBlob: f => f(new Blob(["p"], { type: "image/jpeg" })) })
    return n
  }
  const c = await draw(DivineCompose, { ctx: a.ctx }), input = c.root.all(n => n.localName === "input" && n.attributes.type === "file")[0]
  input.files = [new File(["v"], "a.mp4", { type: "video/mp4" })]
  await c.fire(input, "change"); await until("the video opened", () => !c.button("Post").disabled)
  document.createElement = make
  await c.press("Post")
  return c
}

for (const [name, kind, go] of [["live chat", 1311, sendChat], ["New diVine", 34236, postDivine]]) {
  test(`${name}: a slow signer asked more than once gives one post`, async t => {
    const a = slowAccount(), c = await go(a, t)
    await a.askedAgain(); await a.answer(); await a.answer()
    assert.deepEqual(a.sent.map(e => e.kind), [kind]); assert.equal(pillShows(), false)
    c.unmount(); a.ctx.signer.close()
  })

  test(`${name}: Cancel on the pill sends nothing, however late the signer answers`, async t => {
    const a = slowAccount(), c = await go(a, t)
    await a.askedAgain(); await pillCancel()
    const asked = a.held.length
    await a.answer(); await wait(150)
    assert.equal(a.sent.length, 0); assert.equal(a.held.length, asked, "not asked any more"); assert.equal(pillShows(), false)
    if (name === "live chat") assert.equal(line(c).value, "hello")
    c.unmount(); a.ctx.signer.close()
  })

  test(`${name}: the pill still shows after the page is left, and its Cancel still sends nothing`, async t => {
    const a = slowAccount(), c = await go(a, t)
    await a.askedAgain(); c.unmount(); await settle()
    assert.equal(c.text(), ""); assert.equal(pillShows(), true)
    await pillCancel(); await a.answer()
    assert.equal(a.sent.length, 0); assert.equal(pillShows(), false)
    a.ctx.signer.close()
  })
}
