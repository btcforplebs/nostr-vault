// Copies of one message saved as messages of their own, by a version from before repeats were known, go after a load:
// only what has the same worked-out message id in the same chat, always leaving one, and never at the cost of the store.
import "./support/no-network.mjs"
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { pool } from "../src/net/pool.js"
import { getMessages, loadMessages, resetMessages, rumorFor, watchMessages, wrapFor } from "../src/net/dms.js"
import { forgetReadCache, markRead, readState, unreadTotal } from "../src/net/dm-read.js"
import { dmReactionsFor } from "../src/net/msg-reactions.js"
import { cacheKey, dmCache } from "../src/net/dm-cache.js"
import { savedCopies } from "../src/net/dm-repeats.js"
after(() => pool.destroy())

const A = generateSecretKey(), B = generateSecretKey(), C = generateSecretKey(), ME = getPublicKey(A), THEM = getPublicKey(B), THIRD = getPublicKey(C)
const now = Math.floor(Date.now() / 1000), KEY = cacheKey(ME)
const cryptoOf = (sk, over = {}) => { const c = { enc: 0, dec: 0,
  encrypt: async (peer, t) => { c.enc++; return nip44.encrypt(t, nip44.getConversationKey(sk, peer)) },
  decrypt: async (peer, x) => { c.dec++; return nip44.decrypt(x, nip44.getConversationKey(sk, peer)) }, ...over }; return c }
const hex = n => n.toString(16).padStart(64, "0")
const say = (text, at = now - 60, more = {}) => rumorFor(THEM, ME, text, at, more)
const wrapsOf = (rumor, n) => Promise.all(Array.from({ length: n }, () => wrapFor(rumor, { signer: { signEvent: async t => finalizeEvent(t, B) }, crypto: cryptoOf(B), me: THEM }, ME)))
const saved = (id, rumor, more = {}) => ({ id, rid: rumor.id, from: THEM, peer: THEM, content: rumor.content, at: rumor.created_at, legacy: false, ...more })
let storage, writes, full
beforeEach(() => {
  const m = new Map([["nv-session", JSON.stringify({ pubkey: ME })]]); writes = 0; full = false
  storage = { getItem: k => m.get(k) ?? null, removeItem: k => m.delete(k), setItem: (k, v) => { if (k === KEY) { if (full) throw new Error("QuotaExceededError"); writes++ } m.set(k, String(v)) } }
  forgetReadCache(); readState(ME, { storage, clock: () => now - 3600 }); resetMessages(THIRD)
})
/** Saves rows the way the old version did: every copy its own row. `chunkBytes` small: many chunks. */
const keep = async (rows, chunkBytes) => { const k = dmCache(ME, cryptoOf(A), { storage, chunkBytes }); for (const m of rows) k.add(m); await k.flush(); k.close() }
/** What is stored, opened: [{ m, j }] by chunk. */
const store = async () => Promise.all(JSON.parse(storage.getItem(KEY)).chunks.map(async c => JSON.parse(await cryptoOf(A).decrypt(ME, c))))
const rowIds = async () => (await store()).flatMap(c => c.m.map(r => r[0]))
const open = async (crypto = cryptoOf(A), opts = {}) => { const k = dmCache(ME, crypto, { storage, chunkBytes: 1200, ...opts }); return { k, ...await k.restore() } }
const load = (seed = [], crypto = cryptoOf(A), chunkBytes) => loadMessages({ vault: {}, session: { method: "nip07", pubkey: ME }, signer: {} }, [], { crypto, chat: { query: async () => seed, event: async () => ({ ok: true }) }, cache: { storage, writeAfter: 0, ...(chunkBytes ? { chunkBytes } : {}) } })
const settle = () => new Promise(r => setTimeout(r, 60))
const shown = () => [...getMessages().messages.values()]
const unread = () => unreadTotal(getMessages().messages, ME, undefined, { storage })
/** 3 copies of each of 6 messages, spread so that the copies are in different chunks. */
const spread = () => { const r = Array.from({ length: 6 }, (_, i) => say(`message ${i}`, now - 100 + i)); return Array.from({ length: 18 }, (_, i) => saved(hex(i + 1), r[i % 6])) }

test("saved copies show once, and once stored after that; the wraps don't come back or ask the signer", async () => {
  const w = await wrapsOf(say("hello"), 17), one = await wrapsOf(say("another", now - 50), 1)
  await keep([...w.slice(0, 9).map(e => saved(e.id, say("hello"))), saved(one[0].id, say("another", now - 50))])
  await load([...w, ...one])
  assert.deepEqual([shown().length, unread()], [2, 2])
  await settle()
  assert.equal((await rowIds()).length, 2)
  resetMessages(THIRD)
  const crypto = cryptoOf(A)
  await load([...w, ...one], crypto)
  assert.deepEqual([shown().length, unread(), crypto.dec], [2, 2, 1], "the kept chunk is all that was opened")
})
test("read in any copy is read, whichever copy stays; a reaction stays with the message", async () => {
  const r = say("hello"), w = await wrapsOf(r, 4), like = say("❤️", now - 30, { kind: 7, tags: [["e", r.id], ["k", "14"]] })
  for (const read of w) {
    resetMessages(THIRD); forgetReadCache(); storage.removeItem(`nv-dm-read:${ME}`); readState(ME, { storage, clock: () => now - 3600 })
    storage.removeItem(KEY)
    await keep([...w.map(e => saved(e.id, r)), saved(hex(7), like, { reaction: { target: r.id, emoji: "❤️" }, content: "" }), saved(hex(8), like, { reaction: { target: r.id, emoji: "❤️" }, content: "" })])
    markRead(ME, [saved(read.id, r)], { storage })
    for (let i = 0; i < 2; i++) {
      await load(w); await settle()
      assert.deepEqual([shown().length, unread(), getMessages().reactions.size], [1, 0, 1])
      assert.deepEqual(dmReactionsFor(getMessages().reactions, THEM, { me: ME })(r.id).map(c => c.count), [1])
      resetMessages(THIRD); forgetReadCache()
    }
  }
})
test("copies in several chunks: the last one stays, the store is written whole, once, and nothing else changes", async () => {
  await keep(spread(), 1200)
  const before = await store(); assert.ok(before.length > 3, "several chunks")
  const { k, messages } = await open()
  assert.deepEqual(messages.map(m => m.id), Array.from({ length: 6 }, (_, i) => hex(i + 13)))
  assert.deepEqual(messages[0].also.sort(), [hex(1), hex(7)])
  writes = 0; await k.flush()
  assert.ok(writes <= 2, "the last chunk, then the others together")
  assert.equal((await store()).length, before.length)
  assert.deepEqual(await rowIds(), messages.map(m => m.id))
  const next = await open(), quiet = writes
  assert.deepEqual(next.messages, messages, "the same after another load")
  await next.k.flush(); assert.equal(writes, quiet, "and nothing left to do")
})
test("kind 4s, rows without an id, other chats and different messages with the same words stay", async () => {
  const a = say("ok", now - 60), b = say("ok", now - 59)
  const rows = [saved(hex(1), a), saved(hex(2), b), saved(hex(3), a, { peer: THIRD }), // another chat
    { ...saved(hex(4), a), rid: undefined }, { ...saved(hex(5), a), rid: undefined }, // no id kept
    { ...saved(hex(6), a), legacy: true }, { ...saved(hex(7), a), legacy: true }, // kind 4
    saved(hex(8), a, { content: "other words" }), saved(hex(9), a, { at: now - 5 }), saved(hex(10), a, { from: ME })] // an id that doesn't fit its row
  assert.equal(savedCopies(rows.slice(0, 7)).size, 0)
  assert.equal(savedCopies([rows[0], rows[7]]).size + savedCopies([rows[0], rows[8]]).size + savedCopies([rows[0], rows[9]]).size, 0)
  await keep(rows.slice(0, 7)); const was = storage.getItem(KEY)
  const { k, messages } = await open(cryptoOf(A), { chunkBytes: 60000 }); await k.flush()
  assert.equal(messages.length, 7); assert.equal(storage.getItem(KEY), was, "not even written")
})
test("a signer that stops halfway, seals nothing, or a full store: the stored copies are all still there", async () => {
  for (const how of ["throws", "empty", "full"]) {
    storage.removeItem(KEY); full = false
    await keep(spread(), 1200)
    const was = storage.getItem(KEY); let n = 0
    const good = cryptoOf(A), crypto = cryptoOf(A, how === "full" ? {} : { encrypt: async (p, t) => { if (++n > 1) { if (how === "throws") throw new Error("declined"); return "" } return good.encrypt(p, t) } })
    const { k, messages } = await open(crypto)
    assert.equal(messages.length, 6)
    full = how === "full"; await k.flush(); full = false
    // The last chunk alone may have been written; every message is there in at least one copy, and every chunk opens.
    const all = await store(); assert.equal(all.length, JSON.parse(was).chunks.length, how)
    if (how === "full") assert.equal(storage.getItem(KEY), was)
    else assert.deepEqual(JSON.parse(storage.getItem(KEY)).chunks.slice(0, -1), JSON.parse(was).chunks.slice(0, -1), how)
    const next = await open(); assert.deepEqual(next.messages.map(m => m.content), messages.map(m => m.content), how)
    await next.k.flush(); assert.equal((await rowIds()).length, 6, "done at the next load")
  }
})
test("one chunk and a signer that answers empty: it stays as it was, and a later answer seals it", async () => {
  const rows = [...spread(), saved(hex(99), say("live", now - 10))]
  for (const nothing of ["", undefined]) {
    storage.removeItem(KEY); await keep(rows.slice(0, 18)); const before = storage.getItem(KEY); assert.equal((await store()).length, 1)
    const crypto = cryptoOf(A), real = crypto.encrypt; crypto.encrypt = async () => nothing
    const { k, messages } = await open(crypto, { chunkBytes: undefined }); assert.equal(messages.length, 6)
    await k.flush(); assert.equal(storage.getItem(KEY), before)
    k.add(rows[18]); await k.flush(); assert.equal(storage.getItem(KEY), before, "a new message doesn't cost the saved ones either")
    crypto.encrypt = real; await k.flush(); k.close()
    assert.deepEqual((await rowIds()).sort(), [...rows.slice(12)].map(m => m.id).sort())
  }
})
test("the signer on another account, signed out, or another tab that wrote meanwhile: this cache leaves the store alone", async () => {
  const wrong = () => { throw Object.assign(new Error("other account"), { wrongAccount: true }) }
  for (const how of ["wrong account", "signed out", "other tab"]) {
    storage.removeItem(KEY); storage.setItem("nv-session", JSON.stringify({ pubkey: ME })); await keep(spread(), 1200)
    // The last chunk without copies in it: only the others are to be sealed again.
    const chunks = JSON.parse(storage.getItem(KEY)).chunks
    storage.setItem(KEY, JSON.stringify({ v: 1, chunks: [...chunks, await cryptoOf(A).encrypt(ME, JSON.stringify({ v: 1, me: ME, m: [], j: [hex(99)] }))] }))
    let was = storage.getItem(KEY); const good = cryptoOf(A)
    const { k } = await open(cryptoOf(A, { encrypt: async (p, t) => {
      if (how === "wrong account") wrong()
      if (how === "signed out") storage.setItem("nv-session", JSON.stringify({ pubkey: THIRD }))
      if (how === "other tab") storage.setItem(KEY, (was = JSON.stringify({ v: 1, chunks: chunks.slice(1) })))
      return good.encrypt(p, t) } }))
    await k.flush()
    assert.equal(storage.getItem(KEY), was, how)
  }
})
test("a wrap that repeated a copy that went is still a repeat, also after more loads", async () => {
  const w = await wrapsOf(say("hello"), 5), r = say("hello"), k = dmCache(ME, cryptoOf(A), { storage })
  for (const e of w.slice(0, 3)) k.add(saved(e.id, r))
  k.repeat(w[3].id, w[0].id); k.repeat(w[4].id, w[1].id); await k.flush()
  for (let i = 0; i < 3; i++) {
    resetMessages(THIRD); const crypto = cryptoOf(A); await load(w, crypto); await settle()
    assert.deepEqual([shown().length, crypto.dec], [1, 1]); assert.equal(shown()[0].also.length, 4)
  }
})
test("when the chunk with the copy that stayed is gone, the wraps open again", async () => {
  const w = await wrapsOf(say("hello"), 3), seal = c => cryptoOf(A).encrypt(ME, JSON.stringify({ v: 1, me: ME, ...c }))
  storage.setItem(KEY, JSON.stringify({ v: 1, chunks: [await seal({ m: [], j: [`${w[0].id}:${w[2].id}`, `${w[1].id}:${w[0].id}`] })] }))
  await load(w)
  assert.deepEqual(shown().map(m => m.content), ["hello"])
})
test("a wrap that comes live while the store is still opening", async () => {
  const r = say("hello"), w = await wrapsOf(r, 3); await keep([saved(w[0].id, r), saved(w[1].id, r)])
  let go; const gate = new Promise(res => { go = res }), good = cryptoOf(A), chunk = JSON.parse(storage.getItem(KEY)).chunks[0]
  const crypto = cryptoOf(A, { decrypt: async (p, c) => { if (c === chunk) await gate; return good.decrypt(p, c) } })
  const loading = load([], crypto); let on
  const stop = watchMessages({ vault: {}, session: { method: "nip07", pubkey: ME }, signer: {} }, ["wss://r.example"], { crypto, chat: { event: async () => ({ ok: true }) }, subscribe: (_r, _f, o) => { on = o.onevent; return { close() {} } } })
  await on(w[2]); assert.equal(shown().length, 1)
  go(); await loading; stop()
  assert.deepEqual([shown().length, unread()], [1, 1])
  await settle(); resetMessages(THIRD); await load(w); await settle()
  assert.deepEqual([shown().length, (await rowIds()).length], [1, 1])
})
