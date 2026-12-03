// Messages step 4: sending a reaction (long-press) and taking it back with kind 5, in DMs and groups.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import vm from "node:vm"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { unwrap, rumorFor, getMessages, resetMessages } from "../src/net/dms.js"
import { sendDmReaction, removeDmReaction, reactionTags as dmReactionTags, REACT_FAILED } from "../src/net/dm-react.js"
import { chipsFor, dmReactionsFor, groupReactionsFor, parseDeletion, pickAction, takenBack } from "../src/net/msg-reactions.js"
import { groupDeletion, groupRef, reactionDeleteTags, reactionTags } from "../src/net/group-ref.js"
import { dmHandler } from "../src/napplet/dm-dispatch.js"
import { defaultGrant } from "../src/napplet/policy.js"

const A = generateSecretKey(), B = generateSecretKey(), C = generateSecretKey()
const pk = sk => getPublicKey(sk)
const cryptoOf = sk => ({
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
})
const ctxOf = sk => ({ vault: {}, session: { method: "nip07", pubkey: pk(sk) }, signer: { signEvent: async t => finalizeEvent(t, sk) }, account: { relays: { read: ["wss://r.example"], write: ["wss://w.example"] } } })
const T = "f0".repeat(32)
const fakeRelays = () => {
  const sent = []
  return { sent, publish: (urls, ev) => urls.map(url => { sent.push({ url, ev }); return Promise.resolve("") }), query: async () => [], chat: { event: async () => ({ ok: true }) } }
}

test("DM reaction: a kind 7 rumor with the room's p set, e = the message's rumor id, k, NIP-30; wrapped to them and me", async () => {
  resetMessages(pk(A))
  const msg = rumorFor(pk(B), pk(A), "hello")
  const message = { id: "w".repeat(64), rid: msg.id, from: pk(B), peer: pk(B), content: "hello" }
  const net = fakeRelays()
  const rid = await sendDmReaction(ctxOf(A), pk(B), message, ":blob:", { custom: { code: "blob", url: "https://x.example/b.png" }, crypto: cryptoOf(A), ...net })
  const wraps = [...new Map(net.sent.map(x => [x.ev.id, x.ev])).values()]
  assert.equal(wraps.length, 2, "one for them, one for me")
  const theirs = await unwrap(wraps.find(w => w.tags[0][1] === pk(B)), cryptoOf(B), pk(B))
  assert.equal(theirs.rid, rid)
  assert.deepEqual(theirs.reaction, { target: msg.id, emoji: ":blob:", url: "https://x.example/b.png" })
  assert.equal(theirs.peer, pk(A), "filed under the same chat on their side")
  // Shown at once on my side, as a chip.
  const chips = dmReactionsFor(getMessages().reactions, pk(B), { me: pk(A) })(msg.id)
  assert.deepEqual(chips.map(c => [c.emoji, c.mine, c.mineIds]), [[":blob:", true, [rid]]])
  assert.deepEqual(dmReactionTags({ rid: T, content: "https://x.example/f#nv-dm=abc" }, "🔥"), [["e", T], ["k", "15"]], "a file message is k 15")
})

test("DM take-back: a kind 5 rumor naming the reaction (k 7), sent the same way; the chip goes", async () => {
  resetMessages(pk(A))
  const message = { id: "w".repeat(64), rid: T, from: pk(B), peer: pk(B), content: "hello" }
  const net = fakeRelays()
  const rid = await sendDmReaction(ctxOf(A), pk(B), message, "🔥", { crypto: cryptoOf(A), ...net })
  const before = net.sent.length
  await removeDmReaction(ctxOf(A), pk(B), [rid], { crypto: cryptoOf(A), ...net })
  const del = await unwrap(net.sent.slice(before).find(x => x.ev.tags[0][1] === pk(B)).ev, cryptoOf(B), pk(B))
  assert.deepEqual(del.deletion, { ids: [rid] })
  assert.deepEqual(dmReactionsFor(getMessages().reactions, pk(B), { me: pk(A) })(T), [])
})

test("DM reaction that no relay of theirs takes: gone again, and says so", async () => {
  resetMessages(pk(A))
  const message = { id: "w".repeat(64), rid: T, from: pk(B), peer: pk(B), content: "hello" }
  const publish = urls => urls.map(() => Promise.reject(new Error("blocked")))
  await assert.rejects(sendDmReaction(ctxOf(A), pk(B), message, "🔥", { crypto: cryptoOf(A), publish, query: async () => [], chat: { event: async () => ({}) } }), e => e.message === REACT_FAILED.relays)
  assert.equal(getMessages().reactions.size, 0)
  await assert.rejects(sendDmReaction(ctxOf(A), pk(B), { ...message, rid: undefined }, "🔥", { crypto: cryptoOf(A) }), e => e.message === REACT_FAILED.noTarget)
})

test("a take-back counts only from the reaction's own author, whatever order they arrive in", () => {
  const rs = [{ id: "r1", from: "me", target: T, emoji: "🔥" }, { id: "r2", from: "them", target: T, emoji: "🔥" }]
  assert.deepEqual([...takenBack(rs, [{ from: "them", ids: ["r1"] }])], [], "nobody takes back someone else's")
  assert.deepEqual([...takenBack(rs, [{ from: "me", ids: ["r1", "r2"] }])], ["r1"])
  assert.equal(parseDeletion({ kind: 5, tags: [["e", T], ["e", T], ["k", "7"]] }).ids.length, 1)
  assert.equal(parseDeletion({ kind: 5, tags: [["k", "7"]] }), null)
  // A DM take-back from another person in the room leaves your reaction alone.
  const reactions = new Map([
    ["w1", { id: "w1", rid: "a".repeat(64), from: "me", peer: "p", reaction: { target: T, emoji: "🔥" } }],
    ["w2", { id: "w2", rid: "b".repeat(64), from: "them", peer: "p", deletion: { ids: ["a".repeat(64)] } }],
  ])
  assert.deepEqual(dmReactionsFor(reactions, "p", { me: "me" })(T).map(c => c.emoji), ["🔥"])
})

test("pickAction: your own emoji again takes it back (all of yours under it), anything else reacts", () => {
  const chips = chipsFor([{ id: "1", from: "me", target: T, emoji: "+" }, { id: "2", from: "me", target: T, emoji: "❤️" }, { id: "3", from: "x", target: T, emoji: "😂" }], T, { me: "me" })
  assert.deepEqual(pickAction(chips, "❤️"), { remove: ["1", "2"] })
  assert.deepEqual(pickAction(chips, "😂"), { react: "😂" }, "someone else's emoji is a new reaction of yours")
  assert.deepEqual(pickAction([], "🔥"), { react: "🔥" })
})

test("group reaction and take-back tags (Apple GroupFrames); only the author's kind 5 counts", () => {
  const ref = groupRef("wss://groups.example.com", "g1").ref
  assert.deepEqual(reactionTags(ref, { id: T, from: pk(B) }, "🔥"), [["h", "g1"], ["e", T], ["p", pk(B)], ["k", "9"]])
  assert.deepEqual(reactionTags(ref, { id: T, from: pk(B) }, ":blob:", { code: "blob", url: "https://x.example/b.png" }).at(-1), ["emoji", "blob", "https://x.example/b.png"])
  assert.deepEqual(reactionDeleteTags(ref, ["a".repeat(64)]), [["h", "g1"], ["e", "a".repeat(64)], ["k", "7"]])
  const r = finalizeEvent({ kind: 7, created_at: 1, content: "🔥", tags: reactionTags(ref, { id: T, from: pk(B) }, "🔥") }, A)
  const byOther = finalizeEvent({ kind: 5, created_at: 2, content: "", tags: reactionDeleteTags(ref, [r.id]) }, C)
  const byAuthor = finalizeEvent({ kind: 5, created_at: 2, content: "", tags: reactionDeleteTags(ref, [r.id]) }, A)
  const reactions = new Map([[r.id, { id: r.id, from: pk(A), target: T, emoji: "🔥" }]])
  const del = d => new Map([[d.id, groupDeletion(d, ref)]])
  assert.equal(groupReactionsFor(reactions, { me: pk(A) }, del(byOther))(T).length, 1)
  assert.equal(groupReactionsFor(reactions, { me: pk(A) }, del(byAuthor))(T).length, 0)
  assert.equal(groupDeletion({ ...byAuthor, tags: [["h", "other"], ["e", r.id]] }, ref), null)
})

test("NAP-DM react: first-party only; reacts, or takes yours back, through the shell; `pick` asks the shell's picker", async () => {
  const me = pk(A), b = pk(B)
  const messages = new Map([["w1", { id: "w1", rid: T, peer: b, from: b, at: 1, content: "hey" }]])
  const reactions = new Map()
  const calls = []
  const deps = {
    me, messages: () => messages, reactions: () => reactions, blocked: () => new Set(), trusted: () => new Set(), unread: () => new Map(),
    profile: () => null, onChange: () => () => {}, randomId: () => "x", markRead: () => {},
    react: async (peer, msg, emoji, custom) => { calls.push(["react", peer, msg.id, emoji, custom]); reactions.set("w9", { id: "w9", rid: "c".repeat(64), from: me, peer, reaction: { target: msg.rid, emoji } }) },
    unreact: async (peer, ids) => { calls.push(["unreact", peer, ids]); reactions.set("w10", { id: "w10", rid: "d".repeat(64), from: me, peer, deletion: { ids } }) },
    pickEmoji: async () => ({ emoji: ":blob:", custom: { code: "blob", url: "https://x.example/b.png" } }),
  }
  const h = dmHandler({ grant: defaultGrant({ firstParty: true }), who: {}, push: () => {}, deps })
  const send = react => h.handle({ type: "dm.send", id: "1", recipients: [b], conversationId: b, content: "", react })
  const r1 = await send({ messageId: "w1", emoji: "🔥" })
  assert.equal(r1.ok, true); assert.deepEqual(r1.message.reactions.map(c => [c.emoji, c.mine]), [["🔥", true]])
  const r2 = await send({ messageId: "w1", emoji: "🔥" })
  assert.equal(r2.ok, true); assert.equal(r2.message.reactions, undefined, "taken back")
  assert.deepEqual(calls[1], ["unreact", b, ["c".repeat(64)]])
  await send({ messageId: "w1", pick: true })
  assert.deepEqual(calls[2], ["react", b, "w1", ":blob:", { code: "blob", url: "https://x.example/b.png" }])
  assert.match((await send({ messageId: "nope", emoji: "🔥" })).error, /a message in this conversation/)
  const outside = dmHandler({ grant: defaultGrant({ firstParty: false }), who: {}, push: () => {}, deps })
  assert.match((await outside.handle({ type: "dm.send", id: "2", recipients: [b], conversationId: b, content: "", react: { messageId: "w1", emoji: "🔥" } })).error, /only Nostr Vault's own napplets|private/)
})

test("messages napplet: hold or right-click a bubble for the bar; a pick goes as dm.send `react`", () => {
  const html = fs.readFileSync(new URL("../napplets/messages/index.html", import.meta.url), "utf8")
  assert.match(html, /if \(m\.status !== "failed" && !m\.retrying\) holdToReact\(b, m\)/)
  assert.match(html, /n\.dm\.send\(\{ recipients: membersIn\(to\), conversationId: to, content: "", react: \{ messageId: m\.id, \.\.\.react \} \}\)/)
  assert.match(html, /addEventListener\("contextmenu"/)
  assert.match(html, /\{ \.\.\.m, reactions: undefined, \.\.\.r\.message \}/, "a take-back's answer carries no chips: the old ones must not survive the merge")
})
