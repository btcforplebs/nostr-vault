// Messages step 2: incoming reactions (kind 7) on DM and group messages show as chips, never as bubbles.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import vm from "node:vm"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { parseReaction, chipsFor, chipEmoji, dmReactionsFor, groupReactionsFor } from "../src/net/msg-reactions.js"
import { rumorFor, wrapFor, unwrap } from "../src/net/dms.js"
import { dmCache, cacheKey } from "../src/net/dm-cache.js"
import { groupReaction, reactionFilter, contentFilter, groupRef } from "../src/net/group-ref.js"
import { dmHandler, dmMessage } from "../src/napplet/dm-dispatch.js"
import { defaultGrant } from "../src/napplet/policy.js"

const A = generateSecretKey(), B = generateSecretKey(), C = generateSecretKey()
const pk = sk => getPublicKey(sk)
const cryptoOf = sk => ({
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
})
const envOf = sk => ({ signer: { signEvent: async t => finalizeEvent(t, sk) }, crypto: cryptoOf(sk), me: pk(sk) })
const T = "f0".repeat(32), U = "f1".repeat(32)

test("parseReaction: the last e is the target; content as sent; a NIP-30 picture from its emoji tag, https only", () => {
  assert.deepEqual(parseReaction({ kind: 7, content: "🔥", tags: [["e", U], ["e", T], ["p", pk(A)]] }), { target: T, emoji: "🔥" })
  assert.deepEqual(parseReaction({ kind: 7, content: ":blob:", tags: [["e", T], ["emoji", "blob", "https://x.example/b.png"]] }), { target: T, emoji: ":blob:", url: "https://x.example/b.png" })
  assert.deepEqual(parseReaction({ kind: 7, content: ":blob:", tags: [["e", T], ["emoji", "blob", "http://x.example/b.png"]] }), { target: T, emoji: ":blob:" })
  assert.equal(parseReaction({ kind: 7, content: "🔥", tags: [["p", pk(A)]] }), null, "no target")
  assert.equal(parseReaction({ kind: 7, content: "x".repeat(65), tags: [["e", T]] }), null, "a message, not a reaction")
  assert.equal(parseReaction({ kind: 9, content: "🔥", tags: [["e", T]] }), null)
  assert.equal(chipEmoji("+"), "❤️"); assert.equal(chipEmoji(""), "❤️"); assert.equal(chipEmoji("-"), "👎"); assert.equal(chipEmoji("😂"), "😂")
})

test("chipsFor: one chip per emoji, one count per person, yours marked, blocked and undone left out, most first", () => {
  const me = pk(A), b = pk(B), c = pk(C)
  const rs = [
    { id: "1", from: b, target: T, emoji: "😂" }, { id: "2", from: c, target: T, emoji: "🔥" }, { id: "3", from: me, target: T, emoji: "🔥" },
    { id: "4", from: b, target: T, emoji: "🔥" }, { id: "5", from: b, target: T, emoji: "🔥" }, { id: "6", from: c, target: U, emoji: "👍" },
    { id: "7", from: c, target: T, emoji: "+" },
  ]
  const chips = chipsFor(rs, T, { me })
  assert.deepEqual(chips.map(x => [x.emoji, x.count, x.mine]), [["🔥", 3, true], ["😂", 1, false], ["❤️", 1, false]])
  assert.deepEqual(chipsFor(rs, T, { me, blocked: new Set([b]) }).map(x => [x.emoji, x.count]), [["🔥", 2], ["❤️", 1]])
  assert.deepEqual(chipsFor(rs, T, { me, deleted: new Set(["3"]) }).find(x => x.emoji === "🔥").mine, false)
  assert.deepEqual(chipsFor([], T), [])
})

test("a DM reaction (kind 7 rumor) opens as a reaction, not a message; a message carries its rumor id", async () => {
  const msg = rumorFor(pk(A), pk(B), "hello B")
  const react = rumorFor(pk(B), pk(A), "🔥", undefined, { kind: 7, tags: [["e", msg.id], ["k", "14"]] })
  const wrap = await wrapFor(react, envOf(B), pk(A))
  const got = await unwrap(wrap, cryptoOf(A), pk(A))
  assert.equal(got.reaction.target, msg.id); assert.equal(got.reaction.emoji, "🔥")
  assert.equal(got.peer, pk(B)); assert.equal(got.content, ""); assert.equal(got.rid, react.id)
  const m = await unwrap(await wrapFor(msg, envOf(A), pk(B)), cryptoOf(B), pk(B))
  assert.equal(m.rid, msg.id); assert.equal(m.reaction, undefined)
  // A kind 7 with no message named is nothing at all (not a bubble saying "🔥").
  const bare = rumorFor(pk(B), pk(A), "🔥", undefined, { kind: 7 })
  assert.equal(await unwrap(await wrapFor(bare, envOf(B), pk(A)), cryptoOf(A), pk(A)), null)
})

test("dmReactionsFor: only reactions filed in this conversation count", () => {
  const me = pk(A)
  const reactions = new Map([
    ["w1", { id: "w1", rid: "r1", from: pk(B), peer: pk(B), reaction: { target: T, emoji: "🔥" } }],
    ["w2", { id: "w2", rid: "r2", from: pk(C), peer: pk(C), reaction: { target: T, emoji: "😂" } }], // another chat naming the same id
  ])
  const of = dmReactionsFor(reactions, pk(B), { me })
  assert.deepEqual(of(T).map(c => c.emoji), ["🔥"])
  assert.deepEqual(of(U), []); assert.deepEqual(of(undefined), [])
})

test("the sealed cache keeps a message's rumor id and a reaction, and reads rows kept before them", async () => {
  const ME = pk(A)
  const m = new Map([["nv-session", JSON.stringify({ pubkey: ME })]])
  const storage = { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) }
  const k = dmCache(ME, cryptoOf(A), { storage, writeAfter: 0 })
  k.add({ id: "a".repeat(64), rid: "b".repeat(64), from: pk(B), peer: pk(B), content: "hi", at: 1, legacy: false })
  k.add({ id: "c".repeat(64), rid: "d".repeat(64), from: pk(B), peer: pk(B), content: "", at: 2, legacy: false, reaction: { target: "b".repeat(64), emoji: ":blob:", url: "https://x.example/b.png" } })
  k.add({ id: "e".repeat(64), from: pk(B), peer: pk(B), content: "old shape", at: 3, legacy: false })
  await k.flush()
  const { messages } = await dmCache(ME, cryptoOf(A), { storage }).restore()
  assert.equal(messages[0].rid, "b".repeat(64)); assert.equal(messages[0].reaction, undefined)
  assert.deepEqual(messages[1].reaction, { target: "b".repeat(64), emoji: ":blob:", url: "https://x.example/b.png" })
  assert.equal(messages[2].rid, undefined); assert.equal(messages[2].content, "old shape")
  assert.ok(storage.getItem(cacheKey(ME)))
})

test("groups: reactions have their own REQ (never using up the chat's limit) and parse only for this group", () => {
  const ref = groupRef("wss://groups.example.com", "g1").ref
  assert.deepEqual(reactionFilter(ref), { kinds: [7, 5], "#h": ["g1"], limit: 500 }) // 5: take-backs (step 4)
  assert.deepEqual(contentFilter(ref).kinds, [9])
  const ev = finalizeEvent({ kind: 7, created_at: 5, content: "🔥", tags: [["h", "g1"], ["e", T], ["p", pk(A)], ["k", "9"]] }, B)
  assert.deepEqual(groupReaction(ev, ref), { id: ev.id, from: pk(B), at: 5, target: T, emoji: "🔥" })
  assert.equal(groupReaction({ ...ev, tags: [["h", "other"], ["e", T]] }, ref), null)
  const chips = groupReactionsFor(new Map([[ev.id, groupReaction(ev, ref)]]), { me: pk(B) })(T)
  assert.deepEqual(chips.map(c => [c.emoji, c.mine]), [["🔥", true]])
  // The open chat's REQ (group-sync.js historyFilters, runtime weight round 2).
  const src = fs.readFileSync(new URL("../src/net/group-sync.js", import.meta.url), "utf8")
  assert.match(src, /\[contentFilter\(ref\), reactionFilter\(ref\), moderationFilter\(ref\)\]/, "the chat's REQ asks for both (and admins' deletes, group-admin.js)")
})

test("NAP-DM: a message carries its chips; a reaction landing re-sends the message it names to a subscriber", async () => {
  const me = pk(A), b = pk(B)
  assert.deepEqual(dmMessage({ id: "1", peer: b, from: b, at: 1, content: "x" }, me, null, [{ emoji: "🔥", count: 2, mine: true, from: [me, b] }]).reactions, [{ emoji: "🔥", count: 2, mine: true, from: [me, b] }])
  assert.equal("reactions" in dmMessage({ id: "1", peer: b, from: b, at: 1, content: "x" }, me), false)
  const messages = new Map([["w1", { id: "w1", rid: T, peer: b, from: b, at: 1, content: "hey" }]])
  const reactions = new Map()
  let cb = null
  const pushed = []
  const h = dmHandler({ grant: defaultGrant({ firstParty: true }), who: {}, push: x => pushed.push(x), deps: {
    me, messages: () => messages, reactions: () => reactions, blocked: () => new Set(), trusted: () => new Set(), unread: () => new Map(),
    profile: () => null, onChange: f => { cb = f; return () => {} }, randomId: () => "s1", markRead: () => {},
  } })
  await h.handle({ type: "dm.subscribe", id: "1" })
  reactions.set("w2", { id: "w2", rid: U, from: me, peer: b, reaction: { target: T, emoji: "😂" } })
  cb()
  assert.equal(pushed.length, 1)
  assert.deepEqual(pushed[0].message.reactions.map(c => [c.emoji, c.mine]), [["😂", true]])
  cb()
  assert.equal(pushed.length, 1, "once per reaction")
  const page = await h.handle({ type: "dm.messages", id: "2", conversationId: b })
  assert.equal(page.messages[0].reactions[0].emoji, "😂")
  // Its author takes it back: the message goes again, without the chip.
  reactions.set("w3", { id: "w3", rid: "d".repeat(64), from: me, peer: b, deletion: { ids: [U] } })
  cb()
  assert.equal(pushed.length, 2)
  assert.equal(pushed[1].message.reactions, undefined)
})

test("messages napplet: chips checked and keyed, so a new reaction redraws the bubble", () => {
  const html = fs.readFileSync(new URL("../napplets/messages/index.html", import.meta.url), "utf8")
  const box = {}
  vm.runInNewContext(`${html.slice(html.indexOf("// ---- pure"), html.indexOf("// ---- end pure ----"))}\n;Object.assign(box, { chipsOf, bubbleKey })`, { box, Date })
  assert.deepEqual(JSON.parse(JSON.stringify(box.chipsOf([{ emoji: "🔥", count: 1 }, { emoji: "x".repeat(70), count: 1 }, { emoji: "😂", count: 0 }, null]))), [{ emoji: "🔥", count: 1 }])
  assert.notEqual(box.bubbleKey({ id: "1" }, true), box.bubbleKey({ id: "1", reactions: [{ emoji: "🔥", count: 1 }] }, true))
  assert.notEqual(box.bubbleKey({ id: "1", reactions: [{ emoji: "🔥", count: 1 }] }, true), box.bubbleKey({ id: "1", reactions: [{ emoji: "🔥", count: 2 }] }, true))
})
