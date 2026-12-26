// Unsent private messages survive the page being closed: encrypted, per account, gone once sent, discarded or signed
// out. The real send (net/dms.js) and conversation screen, relays played here, throwaway keys.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { nsecEncode } from "nostr-tools/nip19"
import { saveSession } from "../src/session.js"
import { accountKeys, forgetAccountKeys } from "../src/haven/vault.js"
import { isAppKey } from "../src/net/reset-all.js"
import { chatDraft, chatDraftKey, putChatDraft } from "../src/net/chat-drafts.js"
import { dropFailed, getMessages, resetMessages, sendMessage } from "../src/net/dms.js"
import { NOT_SENT_BEFORE, SOME_HAVE_IT, keepUnsent, stopUnsent, unsentKey } from "../src/net/dm-unsent.js"
import { roomKey } from "../src/net/dm-room.js"
import { pool } from "../src/net/pool.js"
const { ConversationScreen } = await import("../src/screens/ConversationScreen.jsx")
pool.querySync = async () => []

const route = { query: async () => [], event: async () => ({ ok: true }), subscribe: () => () => {}, req: () => () => {} }
function account() {
  const sk = generateSecretKey(), me = getPublicKey(sk), a = { me, sk, asked: [], says: "yes" }
  const conv = pk => nip44.getConversationKey(sk, pk)
  const turn = async what => { a.asked.push(what); if (a.gate) await a.gate; if (a.says === "no") throw new Error("declined") }
  a.crypto = { encrypt: async (pk, t) => { await turn("encrypt"); return a.says === "junk" ? t : nip44.encrypt(t, conv(pk)) }, decrypt: async (pk, t) => { await turn("decrypt"); return nip44.decrypt(t, conv(pk)) } }
  a.ctx = { session: { pubkey: me, method: "nip46" }, signer: { method: "nip46", crypto: a.crypto, signEvent: async t => finalizeEvent(t, sk) }, vault: { outbox: route, inbox: route, feed: route, chat: route }, account: { follows: [], relays: { read: [], write: ["wss://w.example"], listed: [] } } }
  return a
}
const person = () => getPublicKey(generateSecretKey())
let open = []
/** The page opened again as `a`: nothing remembered but localStorage. */
function page(a) {
  for (const [k, keeper] of open.splice(0)) { keeper.stop(); for (const p of k.peers) putChatDraft(chatDraftKey(k.me, "dm", p), { text: "", tokens: {}, items: [], replying: null, status: "", waiting: 0 }) }
  saveSession({ method: "nip46", pubkey: a.me }); resetMessages(a.me)
  const keeper = keepUnsent(a.me, a.crypto, { writeAfter: 5 }), used = { me: a.me, peers: new Set() }
  open.push([used, keeper])
  const key = p => { used.peers.add(p); return chatDraftKey(a.me, "dm", p) }
  return { ...keeper, type: (p, text, more = {}) => putChatDraft(key(p), { text, ...more }), box: p => chatDraft(key(p)) }
}
const pause = (ms = 60) => new Promise(r => setTimeout(r, ms))
const kept = a => localStorage.getItem(unsentKey(a.me))
const refused = () => [Promise.reject(new Error("blocked: test"))], taken = () => [Promise.resolve("")]
const send = (a, p, text, publish, more) => sendMessage(a.ctx, p, text, { crypto: a.crypto, query: async () => [], publish, wait: 50, ...more })
beforeEach(() => { stopUnsent() })

test("half-written: back in the right box after the page is closed, with its @ names and reply; nothing readable is kept", async () => {
  const a = account(), p = person(), other = person(), parent = { id: "1".repeat(64), rid: "2".repeat(64), from: p, content: "the question", at: 5 }
  let c = page(a)
  c.type(p, "meet me at noon @Bo", { tokens: { "@Bo": other }, replying: parent }); await pause()
  for (const words of ["noon", "question", p, other, "@Bo"]) assert.equal(kept(a).includes(words), false, `${words} is readable`)
  assert.deepEqual(a.asked, ["encrypt"], "one signer request")
  c = page(a); await c.ready
  assert.equal(c.box(p).text, "meet me at noon @Bo"); assert.deepEqual(c.box(p).tokens, { "@Bo": other }); assert.deepEqual(c.box(p).replying, parent)
  assert.equal(c.box(other).text, ""); assert.equal(c.box(p).status, "")
  assert.deepEqual(a.asked, ["encrypt", "decrypt"])
})

test("typing asks the signer once, not at every key", async () => {
  const a = account(), p = person(), c = page(a)
  for (const t of ["a", "ab", "abc"]) { c.type(p, t); await pause() }
  assert.deepEqual(a.asked, ["encrypt"])
})

test("not sent: its words are in the box next time, once, and say so; Vault links and other words stay too", async () => {
  const a = account(), p = person(), hosted = { url: "https://m.example/a.jpg", mime: "image/jpeg" }
  let c = page(a)
  await assert.rejects(send(a, p, "did you get this", refused))
  c.type(p, "and this", { items: [{ id: 1, hosted, preview: hosted.url, video: false }, { id: 2, file: {}, preview: "blob:x", video: false }] }); await pause()
  assert.equal(kept(a).includes("did you"), false)
  for (let i = 0; i < 2; i++) {
    c = page(a); await c.ready
    assert.equal(c.box(p).text, "did you get this\nand this"); assert.equal(c.box(p).status, NOT_SENT_BEFORE)
    assert.deepEqual(c.box(p).items.map(x => x.hosted), [hosted], "a picked photo isn't kept")
  }
})

test("closed while it was sending: back in the box, and taken out again once its copy turns up", async () => {
  const a = account(), p = person()
  let c = page(a)
  send(a, p, "on its way", taken, { crypto: { encrypt: () => new Promise(() => {}) } }); await pause(20) // the signer still has it
  const at = [...getMessages().messages.values()][0].at
  assert.ok(kept(a)); c = page(a); await c.ready
  assert.equal(c.box(p).text, "on its way")
  await send(a, person(), "something else", taken) // any news: it isn't that message
  assert.equal(c.box(p).text, "on its way")
  getMessages().messages.set("w", { id: "w", from: a.me, peer: p, content: "on its way", at })
  await send(a, person(), "more news", taken)
  assert.equal(c.box(p).text, ""); assert.equal(c.box(p).status, ""); await pause()
  assert.equal(kept(a), null)
})

test("gone once sent, once removed, and once the box is emptied", async () => {
  const a = account(), p = person(), c = page(a)
  c.type(p, "hello"); await pause(); assert.ok(kept(a))
  c.type(p, ""); await send(a, p, "hello", taken); await pause(); assert.equal(kept(a), null, "sent")
  const e = await send(a, p, "again", refused).catch(e => e); await pause(); assert.ok(kept(a))
  dropFailed(e.failedId); await pause(); assert.equal(kept(a), null, "removed")
  c.type(p, "never mind"); await pause(); assert.ok(kept(a))
  c.type(p, ""); await pause(); assert.equal(kept(a), null, "emptied")
})

test("a photo on its way isn't kept as the words \"(photo)\"", async () => {
  const a = account(), p = person(); page(a)
  await assert.rejects(send(a, p, "", refused, { preview: "(photo)", prepare: async () => { throw new Error("no") } })); await pause()
  assert.equal(kept(a), null)
})

test("can't be encrypted, so not saved: a signer that says no, one that answers in the clear, a message too long, a secret key", async () => {
  for (const says of ["no", "junk"]) {
    const a = account(); a.says = says
    page(a).type(person(), "private"); await pause()
    assert.equal(kept(a), null, says)
  }
  const a = account(), p = person(), q = person(), c = page(a)
  c.type(p, "x".repeat(70_000)); c.type(q, `my key ${nsecEncode(generateSecretKey())}`); await pause()
  assert.equal(kept(a), null)
  c.type(p, "short"); await pause(); assert.ok(kept(a), "the rest still is")
})

test("the signer doesn't open it: what was kept stays, isn't written over, and the signer isn't asked at every key", async () => {
  const a = account(), p = person()
  page(a).type(p, "kept words"); await pause()
  const was = kept(a); a.says = "no"; a.asked.length = 0
  const c = page(a); await c.ready
  c.type(p, "n"); await pause(); c.type(p, "new"); await pause()
  assert.equal(kept(a), was); assert.deepEqual(a.asked, ["decrypt"])
  a.says = "yes"; const d = page(a); await d.ready; assert.equal(d.box(p).text, "kept words")
})

test("typed before the signer has opened what was kept: both are there, the older first", async () => {
  const a = account(), p = person()
  page(a).type(p, "older"); await pause()
  let yes; a.gate = new Promise(r => { yes = r })
  const c = page(a); c.type(p, "newer"); await pause(); yes(); a.gate = null; await c.ready; await pause()
  assert.equal(c.box(p).text, "older\nnewer")
  const d = page(a); await d.ready; assert.equal(d.box(p).text, "older\nnewer")
})

test("per account: another account sees none of it, and can't open it", async () => {
  const a = account(), b = account(), p = person()
  page(a).type(p, "only mine"); await pause()
  const c = page(b); await c.ready; assert.equal(c.box(p).text, ""); assert.deepEqual(b.asked, [])
  localStorage.setItem(unsentKey(b.me), kept(a))
  const d = page(b); await d.ready; assert.equal(d.box(p).text, "")
  localStorage.removeItem(unsentKey(b.me))
})

test("signed out: deleted with the account's other keys, and a page still closing doesn't write it back", async () => {
  const a = account(), p = person(), c = page(a)
  c.type(p, "secret plan"); await pause()
  assert.ok(accountKeys(a.me).includes(unsentKey(a.me))); assert.ok(isAppKey(unsentKey(a.me)), "Reset Everything takes it")
  localStorage.removeItem("nv-session"); forgetAccountKeys(a.me)
  c.type(p, "secret plans"); await c.flush(); await pause()
  assert.equal(kept(a), null)
})

test("two tabs: one writing its conversation leaves the other's alone, under one key", async () => {
  const a = account(), p = person(), q = person(), c = page(a)
  c.type(p, "from the first"); await pause()
  const second = keepUnsent(a.me, a.crypto, { writeAfter: 5 }); await second.ready
  c.type(q, "from the second"); await pause(); second.stop()
  const d = page(a); await d.ready
  assert.equal(d.box(p).text, "from the first"); assert.equal(d.box(q).text, "from the second")
})

test("a room where some have it already: the box says so", async () => {
  const a = account(), one = person(), two = person(), room = roomKey([one, two])
  let c = page(a), n = 0
  await assert.rejects(send(a, room, "hi both", () => (n++ ? refused() : taken()))); await pause()
  assert.ok([...getMessages().messages.values()][0].missed.length === 1)
  c = page(a); await c.ready
  assert.equal(c.box(room).text, "hi both"); assert.equal(c.box(room).status, SOME_HAVE_IT)
})

test("the conversation screen: words left in the box are there after the page closed, with why; Send clears both", async () => {
  const a = account(), p = person()
  page(a); await assert.rejects(send(a, p, "still wanted", refused)); await pause()
  page(a); open.splice(0).forEach(([, k]) => k.stop())
  const c = await draw(ConversationScreen, { ctx: a.ctx, peer: p }); await settle()
  assert.equal(c.first("textarea").value, "still wanted"); assert.match(c.text(), /wasn't sent before the page closed/)
  pool.publish = urls => urls.map(async () => "")
  await c.fire(c.first("form"), "submit"); await settle(6)
  assert.equal(c.first("textarea").value, ""); assert.doesNotMatch(c.text(), /before the page closed/); assert.match(c.text(), /still wanted/)
  for (let i = 0; i < 100 && kept(a); i++) await pause(100) // until a relay has it
  const left = kept(a); c.unmount(); stopUnsent(); assert.equal(left, null)
})
