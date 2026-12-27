// One private message can come in several gift wraps: some senders make one per relay, or wrap it again. It must show and
// count once (net/dm-repeats.js), whichever way each wrap gets here. Throwaway keys, a fake /chat, nothing published.
import "./support/no-network.mjs"
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { pool } from "../src/net/pool.js"
import { conversations, forgetUnopened, getMessages, loadMessages, openMore, openOlder, resetMessages, rumorFor, sendMessage, thread, watchMessages, wrapFor } from "../src/net/dms.js"
import { forgetReadCache, markRead, readState, unreadTotal } from "../src/net/dm-read.js"
import { dmNotices } from "../src/net/dm-notify.js"
import { dmReactionsFor } from "../src/net/msg-reactions.js"
import { dmCache } from "../src/net/dm-cache.js"
after(() => pool.destroy())

const A = generateSecretKey(), B = generateSecretKey(), C = generateSecretKey(), ME = getPublicKey(A), THEM = getPublicKey(B), THIRD = getPublicKey(C)
const now = Math.floor(Date.now() / 1000), START = now - 3600 // Messages was first opened an hour ago
const cryptoOf = (sk, asked = { dec: 0 }) => ({ asked,
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => { asked.dec++; return nip44.decrypt(c, nip44.getConversationKey(sk, peer)) } })
const envOf = sk => ({ signer: { signEvent: async t => finalizeEvent(t, sk) }, crypto: cryptoOf(sk), me: getPublicKey(sk) })
const say = (text, at = now - 60, { from = B, to = ME, ...more } = {}) => rumorFor(getPublicKey(from), to, text, at, more)
const wraps = (rumor, n, from = B) => Promise.all(Array.from({ length: n }, () => wrapFor(rumor, envOf(from), ME)))
const ctxOf = (method = "nip07") => ({ vault: {}, session: { method, pubkey: ME }, signer: envOf(A).signer })
const chatOf = seed => ({ query: async () => seed, event: async () => ({ ok: true }) })
let storage, asked
beforeEach(() => {
  const m = new Map([["nv-session", JSON.stringify({ pubkey: ME })]])
  storage = { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) }
  forgetReadCache(); readState(ME, { storage, clock: () => START }); resetMessages(THIRD); asked = { dec: 0 }
})
const load = (seed, { cache = { storage, writeAfter: 0 }, method } = {}) => loadMessages(ctxOf(method), [], { crypto: cryptoOf(A, asked), chat: chatOf(seed), cache })
const reload = async (seed, opts) => { await new Promise(r => setTimeout(r, 40)); resetMessages(THIRD); asked.dec = 0; await load(seed, opts) }
const live = async evs => {
  let on
  const stop = watchMessages(ctxOf(), ["wss://r.example"], { crypto: cryptoOf(A, asked), chat: chatOf([]), subscribe: (_r, _f, o) => { on = o.onevent; return { close() {} } } })
  for (const ev of evs) await on(ev)
  stop()
}
const older = evs => openOlder(ctxOf(), evs, { crypto: cryptoOf(A, asked), chat: chatOf([]) })
const shown = () => [...getMessages().messages.values()]
const unread = () => unreadTotal(getMessages().messages, ME, undefined, { storage })
const readAll = () => markRead(ME, shown(), { storage })
/** Bubbles, unread. */
const counts = () => [shown().length, unread()]

test("17 wraps of one message, at the first load: one bubble, one unread, one alert", async () => {
  await load(await wraps(say("hello"), 17))
  assert.deepEqual(counts(), [1, 1])
  assert.equal(conversations(getMessages().messages)[0].count, 1)
  assert.equal(dmNotices(getMessages().messages, ME, { mark: START }).notices.length, 1)
})
test("wraps arriving live, one by one and after the message was read: still one, still read", async () => {
  const w = await wraps(say("hello"), 17)
  await load([])
  await live(w.slice(0, 9))
  assert.deepEqual(counts(), [1, 1])
  readAll()
  await live(w.slice(9))
  assert.deepEqual(counts(), [1, 0])
})
test("a repeat found in an older page, and one opened later by the signer (Open more)", async () => {
  const w = await wraps(say("hello"), 3), rest = (await Promise.all(Array.from({ length: 40 }, (_, i) => wraps(say(`m${i}`, now - 100 - i), 1)))).flat()
  await load([w[0]])
  readAll()
  await older([w[1]])
  assert.deepEqual(counts(), [1, 0])
  // Through a bunker 40 open by themselves; the rest wait.
  resetMessages(THIRD)
  const first = { ...w[0], created_at: now }, last = { ...w[2], created_at: 1000 } // opened first, and left waiting
  await load([first, ...rest, last], { method: "nip46", cache: false })
  assert.deepEqual([shown().length, getMessages().more > 0], [40, true])
  while (getMessages().more) await openMore(ctxOf("nip46"), { crypto: cryptoOf(A) })
  assert.equal(shown().length, 41)
})
test("after a reload: one bubble, still read, and the signer isn't asked about the repeats again", async () => {
  const w = await wraps(say("hello"), 17)
  await load(w); readAll()
  await reload(w)
  assert.deepEqual(counts(), [1, 0])
  assert.equal(asked.dec, 1, "the kept chunk only")
  await reload([...w, ...await wraps(say("hello"), 1), ...await wraps(say("new one"), 1)])
  assert.equal(shown().length, 2, "a further wrap of it too")
})
test("another wrap opened first after a reload doesn't make a read chat unread", async () => {
  const w = await wraps(say("hello"), 3)
  await load([w[0]]); readAll()
  // Nothing kept this time: the repeats land first, then the one that was read.
  await reload([], { cache: false })
  await live([w[2], w[1], w[0]])
  assert.deepEqual(counts(), [1, 0])
  assert.equal(readAll(), 0)
})
test("a repeat is only skipped after a reload while the message it repeats is there", async () => {
  const w = await wraps(say("hello"), 2), crypto = cryptoOf(A), k = dmCache(ME, crypto, { storage, writeAfter: 0 })
  const m = i => ({ id: w[i].id, rid: say("hello").id, from: THEM, peer: THEM, content: "hello", at: now - 60, legacy: false })
  k.add(m(0)); k.repeat(w[1].id, w[0].id); await k.flush()
  const back = await dmCache(ME, crypto, { storage }).restore()
  assert.deepEqual(back, { messages: [{ ...m(0), also: [w[1].id] }], junk: [] })
  // Its chunk went (only so many are kept): the other wrap is all there is, so it must open again.
  const sealed = JSON.parse(storage.getItem(`nv-dm-cache:${ME}`)), c = JSON.parse(await crypto.decrypt(ME, sealed.chunks[0]))
  storage.setItem(`nv-dm-cache:${ME}`, JSON.stringify({ ...sealed, chunks: [await crypto.encrypt(ME, JSON.stringify({ ...c, m: [] }))] }))
  await load([w[1]])
  assert.deepEqual(shown().map(x => x.content), ["hello"])
})
test("copies an earlier version saved are one message (more: dm-saved-copies.test.mjs)", async () => {
  const w = await wraps(say("hello"), 4), k = dmCache(ME, cryptoOf(A), { storage })
  for (const { id } of w.slice(0, 3)) k.add({ id, rid: say("hello").id, from: THEM, peer: THEM, content: "hello", at: now - 60, legacy: false })
  await k.flush()
  await load(w)
  assert.deepEqual(counts(), [1, 1])
})
test("different messages with the same words all stay, and so does one in another chat", async () => {
  const room = rumorFor(THEM, [ME, THIRD], "ok", now - 60)
  await load((await Promise.all([wraps(say("ok", now - 60), 2), wraps(say("ok", now - 59), 2), wraps(say("ok", now - 60, { from: C }), 2, C), wraps(room, 2)])).flat())
  assert.deepEqual(counts(), [4, 4])
  assert.equal(thread(getMessages().messages, THEM).length, 2)
})
test("the id the sender wrote is never trusted", async () => {
  // Two messages claiming one id are two; one message claiming two ids is one.
  const x = say("first"), y = say("second")
  await load((await Promise.all([wraps(x, 1), wraps({ ...y, id: x.id }, 1), wraps({ ...y, id: "f".repeat(64) }, 1)])).flat())
  assert.deepEqual(shown().map(m => m.content).sort(), ["first", "second"])
})
test("your own copies from another device, and files", async () => {
  const mine = rumorFor(ME, THEM, "from my phone", now - 50)
  const file = say("https://files.example/a.bin", now - 40, { kind: 15, tags: [["file-type", "image/jpeg"], ["encryption-algorithm", "aes-gcm"], ["decryption-key", "a".repeat(64)], ["decryption-nonce", "b".repeat(24)], ["x", "c".repeat(64)]] })
  await load([...await wraps(mine, 3, A), ...await wraps(file, 3)])
  assert.deepEqual(counts(), [2, 1])
})
test("a reaction and its take-back in several wraps are kept once, and add nothing to the chat", async () => {
  const m = say("hello"), like = say("❤️", now - 30, { kind: 7, tags: [["e", m.id], ["k", "14"]] }), undo = say("", now - 20, { kind: 5, tags: [["e", like.id], ["k", "7"]] })
  const all = [await wraps(m, 2), await wraps(like, 5), await wraps(undo, 5)]
  await load([...all[0], ...all[1]])
  assert.equal(getMessages().reactions.size, 1)
  assert.deepEqual(dmReactionsFor(getMessages().reactions, THEM, { me: ME })(m.id).map(c => c.count), [1])
  assert.deepEqual(counts(), [1, 1])
  await reload(all.flat())
  assert.equal(getMessages().reactions.size, 2)
  assert.deepEqual(dmReactionsFor(getMessages().reactions, THEM, { me: ME })(m.id), [])
  await reload(all.flat())
  assert.equal(asked.dec, 1)
})
test("Try again doesn't ask the signer about repeats", async () => {
  const w = await wraps(say("hello"), 40)
  await load(w, { cache: false })
  asked.dec = 0; forgetUnopened()
  await load(w, { cache: false })
  assert.equal(asked.dec, 0)
})
test("a message sent from here, coming back in another wrap", async () => {
  await load([])
  const ctx = { ...ctxOf(), account: { relays: { read: ["wss://r.example"], write: ["wss://r.example"] } } }, opts = { crypto: cryptoOf(A), chat: chatOf([]), query: async () => [], publish: urls => urls.map(async () => "") }
  await sendMessage(ctx, THEM, "on my way", opts)
  const sent = shown()[0]
  await live(await wraps(rumorFor(ME, THEM, "on my way", sent.at), 3, A))
  assert.deepEqual(shown().map(m => m.id), [sent.id])
})
