// Swipe left on a message to reply, on web (Logen ca5d3a4d): a reply in a DM or multi-person DM is plain NIP-17, its
// kind 14 carrying ["e", <parent rumor id>, ""]; the reader quotes the parent; the kept inbox keeps the link; the
// gesture arms at SWIPE_AT and leaves up/down scrolling alone.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { replyOf, replyTags, parentIn } from "../src/net/dm-reply.js"
import { unwrap, wrapFor, rumorFor, sendMessage, resetMessages, getMessages } from "../src/net/dms.js"
import { dmCache } from "../src/net/dm-cache.js"
import { roomKey } from "../src/net/dm-room.js"
import { encryptFile, fileMessage, parseFileLink } from "../src/net/dm-file.js"
import { swipeOffset, lockAxis, SWIPE_AT, SWIPE_MAX } from "../src/components/swipe-reply.js"

const A = generateSecretKey(), B = generateSecretKey(), C = generateSecretKey()
const pk = sk => getPublicKey(sk)
const cryptoOf = sk => ({
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
})
const envOf = sk => ({ signer: { signEvent: async t => finalizeEvent(t, sk) }, crypto: cryptoOf(sk), me: pk(sk) })
const ctxOf = sk => ({ vault: {}, session: { method: "nip07", pubkey: pk(sk) }, signer: envOf(sk).signer, account: { relays: { read: ["wss://r.example"], write: ["wss://w.example"] } } })
const fakeChat = () => ({ query: async () => [], event: async () => ({ ok: true }) })
const P = "ab".repeat(32)

test("replyTags / replyOf: one e tag with no relay hint; read back from a kind 14 or 15 only, never a mention", () => {
  assert.deepEqual(replyTags(P), [["e", P, ""]])
  assert.deepEqual(replyTags(null), []); assert.deepEqual(replyTags("nope"), [])
  assert.equal(replyOf({ kind: 14, tags: [["p", P], ["e", P, ""]] }), P)
  assert.equal(replyOf({ kind: 14, tags: [["e", P.toUpperCase()]] }), P, "another client's upper-case id still names it")
  assert.equal(replyOf({ kind: 15, tags: [["e", P, "wss://x", "reply"]] }), P)
  assert.equal(replyOf({ kind: 14, tags: [["e", P, "", "mention"]] }), null)
  assert.equal(replyOf({ kind: 7, tags: [["e", P]] }), null, "a reaction's e is its target, not a reply")
  assert.equal(replyOf({ kind: 14, tags: [["e", "short"]] }), null)
  assert.equal(parentIn([{ rid: P, id: "w" }], P).id, "w"); assert.equal(parentIn([], P), null); assert.equal(parentIn([{ rid: P }], null), null)
})

test("a reply wrapped and opened: the reader gets replyTo, the parent's rumor id; a plain message has none", async () => {
  const parent = rumorFor(pk(B), pk(A), "dinner at 7?")
  const reply = rumorFor(pk(A), pk(B), "yes!", undefined, { tags: replyTags(parent.id) })
  assert.deepEqual(reply.tags, [["p", pk(B)], ["e", parent.id, ""]], "p first, then the e (NIP-17)")
  const got = await unwrap(await wrapFor(reply, envOf(A), pk(B)), cryptoOf(B), pk(B))
  assert.equal(got.replyTo, parent.id); assert.equal(got.content, "yes!")
  const plain = await unwrap(await wrapFor(rumorFor(pk(A), pk(B), "hi"), envOf(A), pk(B)), cryptoOf(B), pk(B))
  assert.equal("replyTo" in plain, false)
})

test("sendMessage(replyTo): the kind 14 to them and the self-copy both carry the e tag; the bubble keeps replyTo", async () => {
  resetMessages(pk(A))
  const sent = []
  const publish = (urls, ev) => { sent.push(ev); return [Promise.resolve("ok")] }
  await sendMessage(ctxOf(A), pk(B), "on my way", { crypto: cryptoOf(A), query: async () => [], chat: fakeChat(), publish, replyTo: P })
  const theirs = await unwrap(sent.find(e => e.tags[0][1] === pk(B)), cryptoOf(B), pk(B))
  const mine = await unwrap(sent.find(e => e.tags[0][1] === pk(A)), cryptoOf(A), pk(A))
  assert.equal(theirs.replyTo, P); assert.equal(mine.replyTo, P)
  const bubble = [...getMessages().messages.values()][0]
  assert.equal(bubble.replyTo, P); assert.ok(!bubble.pending)
})

test("a reply in a room goes to everyone with the e tag", async () => {
  resetMessages(pk(A))
  const sent = []
  const publish = (urls, ev) => { sent.push(ev); return [Promise.resolve("ok")] }
  const room = roomKey([pk(B), pk(C)])
  await sendMessage(ctxOf(A), room, "all of us", { crypto: cryptoOf(A), query: async () => [], chat: fakeChat(), publish, replyTo: P })
  for (const sk of [B, C]) {
    const got = await unwrap(sent.find(e => e.tags[0][1] === pk(sk)), cryptoOf(sk), pk(sk))
    assert.equal(got.replyTo, P, "each member's copy names the parent")
  }
})

test("a reply with a photo: its words carry the e tag, the photo after them doesn't", async () => {
  resetMessages(pk(A))
  const enc = await encryptFile(new TextEncoder().encode("\xff\xd8 pic"))
  const sent = []
  const publish = (urls, ev) => { sent.push(ev); return [Promise.resolve("ok")] }
  await sendMessage(ctxOf(A), pk(B), "this one", { crypto: cryptoOf(A), query: async () => [], chat: fakeChat(), publish, replyTo: P, preview: "this one\n(photo)",
    prepare: async () => fileMessage("https://blossom.example/" + "c".repeat(64), enc, { mime: "image/jpeg" }) })
  const opened = await Promise.all(sent.filter(e => e.tags[0][1] === pk(B)).map(w => unwrap(w, cryptoOf(B), pk(B))))
  assert.deepEqual(opened.map(m => [parseFileLink(m.content) ? "photo" : m.content, m.replyTo ?? null]), [["this one", P], ["photo", null]])
  const shown = [...getMessages().messages.values()].sort((a, b) => a.at - b.at)
  assert.deepEqual(shown.map(m => m.replyTo ?? null), [P, null], "the photo bubble shows no quote")
})

test("the kept inbox keeps a reply's parent; a row from before replies still reads", async () => {
  const store = new Map()
  const storage = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, v), removeItem: k => store.delete(k) }
  const me = pk(A), c = cryptoOf(A)
  const opts = { storage, writeAfter: 0, signedIn: () => true }
  const one = dmCache(me, c, opts)
  await one.restore()
  const id1 = "11".repeat(32), id2 = "22".repeat(32), rid = "33".repeat(32)
  one.add({ id: id1, rid, from: pk(B), peer: pk(B), content: "re", at: 100, legacy: false, replyTo: P })
  one.add({ id: id2, rid: "44".repeat(32), from: pk(B), peer: pk(B), content: "plain", at: 101, legacy: false })
  await one.flush()
  const { messages } = await dmCache(me, c, opts).restore()
  assert.equal(messages.find(m => m.id === id1).replyTo, P)
  assert.equal("replyTo" in messages.find(m => m.id === id2), false)
})

test("swipe: 1:1 up to SWIPE_AT, damped after, capped; right and up/down never swipe", () => {
  assert.equal(swipeOffset(0), 0); assert.equal(swipeOffset(30), 0, "right doesn't move it")
  assert.equal(swipeOffset(-40), 40); assert.equal(swipeOffset(-SWIPE_AT), SWIPE_AT)
  assert.equal(swipeOffset(-(SWIPE_AT + 30)), SWIPE_AT + 10); assert.equal(swipeOffset(-500), SWIPE_MAX)
  assert.equal(lockAxis(-3, 2), null, "too small to tell")
  assert.equal(lockAxis(-20, 5), "swipe"); assert.equal(lockAxis(-10, -30), "scroll", "mostly up is a scroll")
  assert.equal(lockAxis(20, 0), "scroll", "right is not a reply"); assert.equal(lockAxis(0, 40), "scroll")
})

test("the bubble: touch swipe ignores a mouse (text stays selectable); pan-y keeps scrolling; GroupChatScreen untouched", () => {
  const hook = fs.readFileSync(new URL("../src/components/swipe-reply.js", import.meta.url), "utf8")
  assert.match(hook, /pointerType === "mouse"/)
  assert.match(hook, /passive: false/)
  const css = fs.readFileSync(new URL("../src/styles/dms.css", import.meta.url), "utf8")
  assert.match(css, /\.dm-bubble\.can-swipe \{[^}]*touch-action: pan-y/)
  assert.match(css, /prefers-reduced-motion/)
  const screen = fs.readFileSync(new URL("../src/screens/ConversationScreen.jsx", import.meta.url), "utf8")
  assert.match(screen, /onReply=\{m\.rid && !m\.pending && !m\.failed/)
  assert.match(screen, /sendDmBatch\(dmSendPlan\(t, items\), \{ replyTo,/, "the reply rides the send (dm-multi-send.js puts it on the first message)")
})
