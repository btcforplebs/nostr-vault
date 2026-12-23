// Cancel on "Still trying your signer…" stops everything behind the request too (Tron, PR 4200): a follow waiting its
// turn, and the rest of a message with pictures. The signer wakes right after Cancel here and answers everything it is
// asked. Throwaway keys; nothing leaves this process.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { wrap } from "../src/signer/nip46.js"
import { cancelSignerRetries, stillTrying, untilCancelled } from "../src/signer/signer-retry.js"
import { setFollow } from "../src/net/follows.js"
import { publishAction } from "../src/net/actions.js"
import { zap } from "../src/net/zaps.js"
import { inTurn } from "../src/net/in-turn.js"
import { getMessages, sendMessage, sendFailure, resetMessages } from "../src/net/dms.js"
import { sendDmBatch, dmSendPlan } from "../src/net/dm-multi-send.js"
import { pool } from "../src/net/pool.js"

const sk = generateSecretKey(), me = getPublicKey(sk), other = () => getPublicKey(generateSecretKey())
const wait = ms => new Promise(r => setTimeout(r, ms))
const until = async f => { for (let i = 0; i < 1000 && !f(); i++) await wait(5); assert.ok(f()) }
const FAST = { windowMs: 5000, tryMs: 40, holdMs: 120, backoffMs: [10, 20], maxWaiting: 2 }
const sent = []
pool.publish = (urls, ev) => { sent.push(ev); return urls.map(() => Promise.resolve("ok")) }

/** A bunker that is asleep until `wake()`, which also answers what it was asked while asleep. */
function bunker() {
  const held = [], s = { asked: 0, awake: false }
  const b = {
    signEvent: t => { s.asked++; return new Promise(ok => { const go = () => ok(finalizeEvent(structuredClone(t), sk)); s.awake ? go() : held.push(go) }) },
    nip44Encrypt: async (peer, text) => nip44.encrypt(text, nip44.getConversationKey(sk, peer)), logout: async () => {}, close: () => {},
  }
  return Object.assign(s, { signer: wrap(Promise.resolve(b), { pubkey: me, plan: FAST, ms: 500 }), wake: () => { s.awake = true; held.splice(0).forEach(go => go()) } })
}
const vault = { outbox: { event: async () => ({ ok: true, message: "" }), query: async () => [] }, feed: { query: async () => [] }, chat: { event: async () => ({ ok: true }), query: async () => [] } }
const ctxOf = b => ({ session: { pubkey: me, method: "nip46" }, signer: b.signer, vault, account: { relays: { read: ["wss://one.example"], write: ["wss://one.example"] } } })
const base = finalizeEvent({ kind: 3, created_at: 1700000000, tags: [["p", other()]], content: "" }, sk)
const relays = ["wss://one.example", "wss://two.example"]
const follow = (b, target) => setFollow({ vault, signer: b.signer, pubkey: me, target, follow: true, readRelays: relays, writeRelays: relays, ownRelays: relays, known: [],
  ask: async (_u, f) => ({ events: f.kinds.includes(3) ? [base, ...sent.filter(e => e.kind === 3)] : [], answered: true }) }).then(() => "ok", e => e)
const query = async () => [finalizeEvent({ kind: 10050, created_at: 1700000000, tags: [["relay", "wss://in.example"]], content: "" }, sk)]
const failedIn = peer => [...getMessages().messages.values()].filter(m => m.peer === peer && m.failed)

test("two follows, Cancel: the one waiting its turn isn't signed or sent, and both say you stopped; the next one works", async () => {
  sent.length = 0
  const b = bunker(), p = follow(b, other()), q = follow(b, other())
  await until(stillTrying)
  cancelSignerRetries(); const asked = b.asked; b.wake()
  for (const e of [await p, await q]) { assert.equal(e.code, "cancelled"); assert.equal(e.message, "Couldn't follow: you stopped waiting for your signer. Nothing changed.") }
  await wait(100)
  assert.equal(sent.length, 0); assert.equal(b.asked, asked, "the signer isn't asked for the second")
  assert.equal(await follow(b, other()), "ok"); assert.equal(sent.filter(e => e.kind === 3).length, 1)
})

test("a change that had started, but not reached the signer, stops as well", async () => {
  sent.length = 0
  const b = bunker(); b.awake = true
  let go; const looking = new Promise(r => { go = r })
  // A zap looking up the address, and a post about to be signed.
  const zapped = zap(ctxOf(b), { recipient: other(), sats: 21 }, { wallet: { status: "ready" }, lnOf: () => looking, pay: () => assert.fail("paid"),
    fetchImpl: async () => new Response(JSON.stringify({ callback: "https://ln.example/cb", minSendable: 1000, maxSendable: 1e9, allowsNostr: true, nostrPubkey: other(), tag: "payRequest" })) }).then(() => "ok", e => e)
  const post = publishAction(ctxOf(b), { kind: 1, created_at: 1700000001, tags: [], content: "x" }).then(() => "ok", e => e)
  const s = untilCancelled(b.signer)
  cancelSignerRetries(); go({ lud16: "a@ln.example" })
  for (const e of [await zapped, await post]) assert.equal(e.cancelled, true, String(e?.message ?? e))
  await assert.rejects(s.signEvent({ kind: 1, created_at: 1, tags: [], content: "" }), e => e.cancelled)
  await assert.rejects(s.crypto.encrypt(me, "x"), e => e.cancelled)
  assert.equal(b.asked, 0); assert.equal(sent.length, 0)
  assert.equal(await inTurn("later", async () => "ok"), "ok")
})

test("words + 2 pictures + a Vault link, Cancel: nothing goes out, nothing is uploaded, all four stay as Not sent, and Try again sends one", async () => {
  sent.length = 0; resetMessages(me)
  const b = bunker(), ctx = ctxOf(b), peer = other()
  let uploads = 0
  const lockFile = async () => { uploads++; return { content: "https://m.example/x", tags: [["file-type", "image/jpeg"]], shown: "(photo)" } }
  const steps = dmSendPlan("hello", [{ file: {} }, { file: {} }, { hosted: { url: "https://m.example/2.jpg" } }])
  const p = sendDmBatch(steps, { lockFile, send: (t, o) => sendMessage(ctx, peer, t, { ...o, query, wait: 200 }) })
  await until(stillTrying)
  cancelSignerRetries(); b.wake()
  const errs = await p
  await wait(100)
  assert.equal(sent.length, 0); assert.equal(uploads, 0)
  assert.deepEqual(errs.map(sendFailure), Array(4).fill("You stopped waiting for your signer, so this message wasn't sent."))
  const kept = failedIn(peer)
  assert.deepEqual(kept.map(m => m.content), ["hello", "(photo)", "(photo)", "https://m.example/2.jpg"])
  await kept[1].resend()
  assert.equal(uploads, 1); assert.equal(failedIn(peer).length, 3); assert.equal(sent.filter(e => e.kind === 1059).length, 2, "theirs and your copy")
})

test("Cancel while a picture is still uploading: it isn't sent, and Try again uses the upload it has", async () => {
  sent.length = 0; resetMessages(me)
  const b = bunker(), peer = other(); b.awake = true
  let done, uploads = 0; const up = new Promise(r => { done = r })
  const p = sendMessage(ctxOf(b), peer, "look", { query, wait: 200, preview: "look\n(photo)", prepare: async () => { uploads++; await up; return { content: "https://m.example/x", tags: [["file-type", "image/jpeg"]], shown: "(photo)" } } }).then(() => "ok", sendFailure)
  await wait(10); cancelSignerRetries(); done()
  assert.match(await p, /this message wasn't sent/); assert.equal(b.asked, 0); assert.equal(sent.length, 0)
  const [m] = failedIn(peer); assert.equal(m.content, "look\n(photo)")
  await m.resend()
  assert.equal(uploads, 1); assert.equal(sent.filter(e => e.kind === 1059).length, 4, "the words and the picture, theirs and yours")
})

test("the words went out, then Cancel on the picture: only the picture says it wasn't sent", async () => {
  sent.length = 0; resetMessages(me)
  const b = bunker(), peer = other(); b.awake = true
  const file = { content: "words", tags: [["file-type", "image/jpeg"]], shown: "(photo)" }
  const p = sendMessage(ctxOf(b), peer, "words", { query, wait: 200, prepare: async () => file, publish: (u, ev) => { b.awake = false; sent.push(ev); return u.map(() => Promise.resolve("")) } }).then(() => "ok", sendFailure)
  await until(stillTrying); cancelSignerRetries()
  assert.equal(await p, "You stopped waiting for your signer, so this message wasn't sent.")
  assert.deepEqual(failedIn(peer).map(m => m.content), ["(photo)"])
  assert.equal(sent.length, 2)
})

test("the signer refuses one half of a message: the other half isn't asked for any more", async () => {
  sent.length = 0; resetMessages(me)
  const b = bunker(), ctx = ctxOf(b), real = b.signer; let n = 0
  ctx.signer = { ...real, signEvent: (t, o) => (++n === 1 ? wait(100).then(() => { throw new Error("no") }) : real.signEvent(t, o)) }
  assert.equal(await sendMessage(ctx, other(), "x", { query, wait: 200 }).then(() => "ok", sendFailure), "Your signer didn't seal the message, so it wasn't sent.")
  assert.equal(stillTrying(), false); const asked = b.asked
  b.wake(); await wait(150); assert.equal(b.asked, asked); assert.equal(sent.length, 0)
})
