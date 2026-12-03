// Multi-person NIP-17 messages (groups plan §4, the web twin of Apple #2945/#2948): a message to several people files
// under one room keyed by everyone in it, a reply goes to every member (one wrap each), a partial send names who it
// missed and Try again goes to them alone. Throwaway keys, a fake /chat and a stubbed network: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { rumorFor, wrapFor, unwrap, resetMessages, getMessages, sendMessage, conversations, threadShown, peerOf } from "../src/net/dms.js"
import { roomKey, roomOf, membersOf, isPeerId, isRoom, convHidden, sendMembers, MAX_ROOM } from "../src/net/dm-room.js"
import { splitConversations } from "../src/net/dm-trust.js"
import { unreadCounts, forgetReadCache } from "../src/net/dm-read.js"
import { dmNotices, dmOnScreen } from "../src/net/dm-notify.js"
import { mutedWordPeers } from "../src/net/dm-muted.js"
import { dmLinkOf } from "../src/napplet/dm-open.js"
import { deskRedirect, phoneRedirect } from "../src/desktop/routes.js"

const ME = generateSecretKey(), AL = generateSecretKey(), BO = generateSecretKey(), CA = generateSecretKey()
const pk = sk => getPublicKey(sk)
const cryptoOf = sk => ({
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
})
const envOf = sk => ({ signer: { signEvent: async t => finalizeEvent(t, sk) }, crypto: cryptoOf(sk), me: pk(sk) })
const plain = ev => JSON.parse(JSON.stringify(ev))
function fakeChat() {
  const stored = []
  return { stored, query: async () => [], event: async ev => { stored.push(plain(ev)); return { ok: true, message: "" } } }
}
const ctxOf = sk => ({ vault: {}, session: { method: "nip07", pubkey: pk(sk) }, signer: envOf(sk).signer, account: { relays: { read: ["wss://read.example"], write: ["wss://me-write.example"] } } })
// Each member's DM inbox is "wss://<name>.example"; `dead` names the ones whose relay refuses.
const inboxes = new Map([[pk(AL), "wss://al.example"], [pk(BO), "wss://bo.example"], [pk(CA), "wss://ca.example"]])
const query = async (relays, f) => {
  const url = inboxes.get(f.authors[0])
  return url ? [finalizeEvent({ kind: 10050, created_at: 2, tags: [["relay", url]], content: "" }, [AL, BO, CA].find(s => pk(s) === f.authors[0]))] : []
}
const network = dead => {
  const sent = []
  const publish = (urls, ev) => { sent.push({ url: urls[0], ev }); return [dead.has(urls[0]) ? Promise.reject(new Error("closed")) : Promise.resolve("ok")] }
  return { sent, publish }
}
const room = roomKey([pk(AL), pk(BO)])

test("a room is keyed by everyone in it but you, sorted; one other person is still their pubkey", () => {
  assert.equal(roomKey([pk(AL)]), pk(AL))
  assert.equal(roomKey([pk(BO), pk(AL), pk(BO)]), roomKey([pk(AL), pk(BO)]))
  assert.ok(isRoom(room) && isPeerId(room))
  assert.deepEqual(membersOf(room), [pk(AL), pk(BO)].sort())
  assert.ok(isPeerId(pk(AL)))
  for (const bad of [`room:${pk(AL)}`, `room:${pk(AL)},${pk(AL)}`, `room:${[pk(AL), pk(BO)].sort().reverse().join(",")}`, "room:x,y", "nope"]) assert.equal(isPeerId(bad), false, bad)
})

test("roomOf: theirs files under the sender plus every other p; mine under everyone I sent to; a rumor not naming me is not mine", () => {
  assert.equal(roomOf(rumorFor(pk(AL), [pk(ME), pk(BO)], "x"), pk(ME)), room)
  assert.equal(roomOf(rumorFor(pk(AL), [pk(ME)], "x"), pk(ME)), pk(AL), "a one-to-one is unchanged")
  assert.equal(roomOf(rumorFor(pk(ME), [pk(AL), pk(BO)], "x"), pk(ME)), room)
  assert.equal(roomOf(rumorFor(pk(ME), [pk(ME)], "x"), pk(ME)), pk(ME), "a note to self")
  assert.equal(roomOf(rumorFor(pk(AL), [pk(BO), pk(CA)], "x"), pk(ME)), null)
})

test("a message Alice sends to {me, Bob} opens in the room, and Bob's reply lands in the same room (it used to split)", async () => {
  const fromAl = rumorFor(pk(AL), [pk(ME), pk(BO)], "hi both")
  const fromBo = rumorFor(pk(BO), [pk(AL), pk(ME)], "hey")
  const a = await unwrap(await wrapFor(fromAl, envOf(AL), pk(ME)), cryptoOf(ME), pk(ME))
  const b = await unwrap(await wrapFor(fromBo, envOf(BO), pk(ME)), cryptoOf(ME), pk(ME))
  assert.deepEqual([a.peer, a.from, b.peer, b.from], [room, pk(AL), room, pk(BO)])
  const one = await unwrap(await wrapFor(rumorFor(pk(AL), pk(ME), "just you"), envOf(AL), pk(ME)), cryptoOf(ME), pk(ME))
  const msgs = new Map([a, b, one].map(m => [m.id, m]))
  assert.deepEqual(conversations(msgs).map(c => [c.peer, c.count]).sort(), [[pk(AL), 1], [room, 2]].sort())
})

test("a reply in a room: one rumor p-tagging every member, one wrap per member to their own relays, your copy last", async () => {
  resetMessages(pk(ME))
  const { sent, publish } = network(new Set())
  const chat = fakeChat()
  const { relays } = await sendMessage(ctxOf(ME), room, "to everyone", { crypto: cryptoOf(ME), query, chat, publish })
  assert.deepEqual(sent.map(s => s.url).sort(), ["wss://al.example", "wss://bo.example", "wss://me-write.example"])
  assert.equal(sent.at(-1).url, "wss://me-write.example", "your own copy goes only once everyone has it")
  const forAl = sent.find(s => s.url === "wss://al.example").ev, forBo = sent.find(s => s.url === "wss://bo.example").ev
  assert.deepEqual([forAl.tags, forBo.tags], [[["p", pk(AL)]], [["p", pk(BO)]]], "each wrap names only its recipient")
  const al = await unwrap(forAl, cryptoOf(AL), pk(AL)), bo = await unwrap(forBo, cryptoOf(BO), pk(BO))
  // Alice files it under {me, Bob}, Bob under {me, Alice}: the same room seen from each seat.
  assert.deepEqual([al.content, al.peer, bo.content, bo.peer], ["to everyone", roomKey([pk(ME), pk(BO)]), "to everyone", roomKey([pk(ME), pk(AL)])])
  assert.deepEqual(chat.stored.map(e => e.id), [sent.at(-1).ev.id])
  const [m] = getMessages().messages.values()
  assert.deepEqual([m.id, m.peer, m.failed, m.pending], [sent.at(-1).ev.id, room, undefined, undefined], "the bubble is the sent message under its own copy's wrap id")
  assert.ok(relays.every(r => r.ok))
})

test("a partial send is Not sent, names who it missed, sends no own copy, and Try again goes to them alone with the same rumor", async () => {
  resetMessages(pk(ME))
  const dead = new Set(["wss://bo.example"])
  const { sent, publish } = network(dead)
  const chat = fakeChat()
  const err = await sendMessage(ctxOf(ME), room, "half", { crypto: cryptoOf(ME), query, chat, publish }).catch(e => e)
  assert.equal(err.message, "Not delivered to 1 of 2 people.")
  const [failed] = getMessages().messages.values()
  assert.equal(err.failedId, failed.id, "the error names the bubble it left")
  assert.deepEqual([failed.peer, failed.missed, failed.pending, typeof failed.failed], [room, [pk(BO)], false, "string"])
  assert.ok(!sent.some(s => s.url === "wss://me-write.example") && !chat.stored.length, "no own copy: it would show half-sent as sent on your other devices")
  const firstRumor = (await unwrap(sent.find(s => s.url === "wss://al.example").ev, cryptoOf(AL), pk(AL)))

  dead.clear(); sent.length = 0
  await failed.resend()
  assert.deepEqual(sent.map(s => s.url), ["wss://bo.example", "wss://me-write.example"], "only the missed member, then your copy")
  const bo = await unwrap(sent[0].ev, cryptoOf(BO), pk(BO))
  assert.equal(bo.at, firstRumor.at, "the same rumor time: one message, not two")
  const mine = await unwrap(sent[1].ev, cryptoOf(ME), pk(ME))
  assert.deepEqual([mine.peer, mine.content], [room, "half"], "your own copy still names the whole room")
  const left = [...getMessages().messages.values()]
  assert.deepEqual(left.map(m => [m.id, !!m.failed]), [[sent[1].ev.id, false]])
})

test("a sent bubble is matched by its own wrap id, never by text: two identical messages, one half-failed, stay apart", async () => {
  resetMessages(pk(ME))
  const dead = new Set()
  const { sent, publish } = network(dead)
  await sendMessage(ctxOf(ME), room, "ok", { crypto: cryptoOf(ME), query, chat: fakeChat(), publish })
  dead.add("wss://al.example")
  await sendMessage(ctxOf(ME), room, "ok", { crypto: cryptoOf(ME), query, chat: fakeChat(), publish }).catch(() => {})
  const rows = [...getMessages().messages.values()].map(m => [m.content, !!m.failed, m.missed ?? null])
  assert.deepEqual(rows, [["ok", false, null], ["ok", true, [pk(AL)]]])
  assert.equal(sent.filter(s => s.url === "wss://me-write.example").length, 1, "only the fully sent one has an own copy")
})

test("a failed room message is memory only: nothing a reload brings back can resend to the whole room", async () => {
  resetMessages(pk(ME))
  const { publish } = network(new Set(["wss://bo.example"]))
  await sendMessage(ctxOf(ME), room, "x", { crypto: cryptoOf(ME), query, chat: fakeChat(), publish }).catch(() => {})
  resetMessages(pk(ME)) // what a reload starts from: the failed bubble and its resend are gone
  assert.equal(getMessages().messages.size, 0)
  // And a forged Try again can't widen the room: `only` must be members of it.
  await assert.rejects(sendMessage(ctxOf(ME), room, "x", { crypto: cryptoOf(ME), query, chat: fakeChat(), publish, room: { rumor: rumorFor(pk(ME), membersOf(room), "x"), only: [pk(CA)] } }), /wasn't sent/)
  await assert.rejects(sendMessage(ctxOf(ME), room, "x", { crypto: cryptoOf(ME), query, chat: fakeChat(), publish, room: { rumor: rumorFor(pk(ME), membersOf(room), "x"), only: [] } }), /wasn't sent/)
})

test("every wrap is sealed before any is published: a signer refusing one member sends nothing to anyone", async () => {
  resetMessages(pk(ME))
  const { sent, publish } = network(new Set())
  let n = 0
  const crypto = { ...cryptoOf(ME), encrypt: async (peer, t) => { if (++n === 2) throw new Error("user declined"); return cryptoOf(ME).encrypt(peer, t) } }
  await assert.rejects(sendMessage(ctxOf(ME), room, "x", { crypto, query, chat: fakeChat(), publish }), /signer/)
  assert.equal(sent.length, 0)
  const [failed] = getMessages().messages.values()
  assert.deepEqual(failed.missed, membersOf(room), "Try again goes to everyone it never reached")
})

test("sending: rooms of more than MAX_ROOM people, or one naming you, are refused before anything shows", async () => {
  const many = Array.from({ length: MAX_ROOM + 1 }, () => pk(generateSecretKey()))
  assert.match(sendMembers(roomKey(many), pk(ME)).reason, /more than 25/)
  assert.match(sendMembers(roomKey([pk(ME), pk(AL)]), pk(ME)).reason, /can't be answered/)
  resetMessages(pk(ME))
  await assert.rejects(sendMessage(ctxOf(ME), roomKey(many), "x", { crypto: cryptoOf(ME), query, chat: fakeChat(), publish: () => [Promise.resolve("ok")] }), /more than 25/)
  assert.equal(getMessages().messages.size, 0)
})

const msg = (id, from, peer, content = "hi", at = 100) => [id, { id, from, peer, content, at, legacy: false }]

test("blocking: a room hides only when everyone else is blocked; a blocked member's own messages are hidden in it", () => {
  const msgs = new Map([msg("1", pk(AL), room, "from al", 100), msg("2", pk(BO), room, "from bo", 200)])
  assert.deepEqual(conversations(msgs, new Set([pk(BO)])).map(c => [c.peer, c.last.id]), [[room, "1"]], "Bob's message doesn't make the last line")
  assert.deepEqual(conversations(msgs, new Set([pk(AL), pk(BO)])), [])
  assert.deepEqual(threadShown(msgs, room, { blocked: new Set([pk(BO)]), me: pk(ME) }).map(m => m.id), ["1"])
  assert.ok(convHidden(room, new Set([pk(AL), pk(BO)])) && !convHidden(room, new Set([pk(AL)])))
  forgetReadCache()
  const storage = { getItem: () => JSON.stringify({ before: 0, read: [] }), setItem() {} }
  assert.equal(unreadCounts(msgs, pk(ME), new Set([pk(BO)]), { storage }).get(room), 1, "a blocked member's message isn't unread")
})

test("Inbox or Requests: a room is in the inbox when anyone in it is trusted, or you wrote in it", () => {
  const msgs = new Map([msg("1", pk(AL), room)])
  const list = conversations(msgs)
  assert.equal(splitConversations(list, msgs, pk(ME), new Set([pk(BO)])).inbox.length, 1)
  assert.equal(splitConversations(list, msgs, pk(ME), new Set()).requests.length, 1)
  msgs.set("2", { id: "2", from: pk(ME), peer: room, content: "yo", at: 101 })
  assert.equal(splitConversations(conversations(msgs), msgs, pk(ME), new Set()).inbox.length, 1)
})

test("a muted word from a member hides the room; your own words never do", () => {
  const words = ["spoiler"]
  assert.deepEqual([...mutedWordPeers(new Map([msg("1", pk(BO), room, "a spoiler")]), words)], [room])
  assert.deepEqual([...mutedWordPeers(new Map([msg("1", pk(ME), room, "a spoiler")]), words)], [])
})

test("a notification names the room message's sender and opens the room", () => {
  const { notices } = dmNotices(new Map([msg("1", pk(BO), room, "hey", 200)]), pk(ME), { mark: 100, now: 300, nameOf: p => (p === pk(BO) ? "Bob" : "") })
  assert.deepEqual(notices.map(n => [n.body, n.href]), [["From Bob", `#/dm/${room}`]])
  const shown = { visibilityState: "visible" }
  assert.equal(dmOnScreen(shown, `#/dm/${room}`), room)
  assert.equal(dmOnScreen(shown, `#/dm/${encodeURIComponent(room)}`), room)
  assert.equal(dmOnScreen(shown, `#/messages?dm=${encodeURIComponent(room)}`), room)
})

test("addresses: #/dm/<room> opens on the phone, beside the list on a wide window, and in the Messages napplet", () => {
  assert.equal(peerOf(`#/dm/${room}`), room)
  assert.equal(peerOf(`#/dm/room:${pk(AL)}`), null)
  assert.equal(dmLinkOf(`https://x.example/#/dm/${room}`), room)
  const desk = deskRedirect(`#/dm/${room}`, "#/messages")
  assert.equal(new URLSearchParams(desk.split("?")[1]).get("dm"), room)
  assert.equal(phoneRedirect(desk), `#/dm/${room}`)
})
