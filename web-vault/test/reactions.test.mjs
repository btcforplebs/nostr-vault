// Emoji reactions in voice rooms and on livestreams (voice room plan §5/5b/5c, Logen go c6cc3969): the burst helper's
// caps, the room's LiveKit data path (a faked livekit-client room: no server, no microphone) and the stream's kind 7
// with throwaway keys and a faked pool (no relay). Apple and Android copy the numbers and cases here.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { REACTIONS, addReaction, liveBubbles, newBurst, nextFade, oneEmoji, quickBar, sendGate } from "../src/net/reaction-burst.js"
import { REACTION_TOPIC, decodeRoomReaction, encodeRoomReaction } from "../src/net/voice-reactions.js"
import { REACTION_SLACK_S, openReactionFeed, reactionFilter, reactionRow, reactionTemplate } from "../src/readers/live-reactions.js"
import { currentRoom, joinVoiceRoom, onRoomReaction } from "../src/net/groups-voice.js"
import { groupRef } from "../src/net/group-ref.js"

const A = "a".repeat(64), B = "b".repeat(64), C = "c".repeat(64)
let n = 0
const r = (from, emoji, at = 0, extra = {}) => ({ id: `id${n++}`, from, emoji, at, ...extra })

test("the contract's numbers, written once for all three apps", () => {
  assert.deepEqual({ ...REACTIONS }, { senderMax: 5, senderWindowMs: 2000, groupMs: 3000, maxBubbles: 4, backlogMs: 10000, sendGapMs: 300, faces: 3, burstMax: 20, memoryMax: 2000 })
  assert.equal(REACTION_TOPIC, "nv.reaction")
})

test("one emoji only: text, two emoji, markup and long strings are refused", () => {
  assert.equal(oneEmoji("🔥"), "🔥")
  assert.equal(oneEmoji("👍🏽"), "👍🏽", "a skin tone is one grapheme")
  assert.equal(oneEmoji("🏳️‍🌈"), "🏳️‍🌈")
  for (const bad of ["", "a", "🔥🔥", "<b>🔥</b>", "+", "🔥".repeat(20), null, 7, {}]) assert.equal(oneEmoji(bad), "", String(bad))
})

test("dedupe by id: the same kind 7 from every relay, and your own echo, count once", () => {
  const b = newBurst()
  const x = r(A, "🔥")
  assert.equal(addReaction(b, x, 0), true)
  assert.equal(addReaction(b, { ...x }, 10), false)
  assert.equal(liveBubbles(b, 10)[0].count, 1)
})

test("per sender: at most 5 in any 2 s, the rest dropped silently; a new window lets them in again", () => {
  const b = newBurst()
  const took = [0, 100, 200, 300, 400, 500, 600].map(t => addReaction(b, r(A, "🔥"), t))
  assert.deepEqual(took, [true, true, true, true, true, false, false])
  assert.equal(addReaction(b, r(B, "🔥"), 700), true, "another person isn't held back")
  assert.equal(addReaction(b, r(A, "🔥"), 2100), true, "the first one is out of the window")
})

test("the same emoji inside 3 s is one bubble ×N with the first 3 faces; each arrival restarts its fade", () => {
  const b = newBurst()
  ;[A, B, C, "d".repeat(64)].forEach((pk, i) => addReaction(b, r(pk, "🔥"), i * 1000))
  const up = liveBubbles(b, 3000)
  assert.equal(up.length, 1); assert.equal(up[0].count, 4); assert.deepEqual(up[0].faces, [A, B, C])
  assert.equal(nextFade(b, 3000), 3000, "the last arrival at 3 s keeps it up until 6 s")
  assert.equal(liveBubbles(b, 6000).length, 0); assert.equal(nextFade(b, 6000), null, "no timer once nothing is up")
  addReaction(b, r(A, "🔥"), 7000)
  assert.equal(liveBubbles(b, 7000)[0].count, 1, "after the fade, a new bubble")
})

test("at most 4 bubbles: a fifth emoji replaces the one with the smallest count, the oldest of those", () => {
  const b = newBurst()
  addReaction(b, r(A, "🔥"), 0); addReaction(b, r(B, "🔥"), 10)
  addReaction(b, r(A, "😂"), 20); addReaction(b, r(A, "👏"), 30); addReaction(b, r(B, "❤️"), 40)
  addReaction(b, r(C, "😮"), 50)
  assert.deepEqual(liveBubbles(b, 60).map(x => x.emoji), ["🔥", "👏", "❤️", "😮"], "😂 (count 1, oldest) went; 🔥 (count 2) stayed")
})

test("backlog never floats: older than 10 s when it arrives is ignored; your own tap shows at once", () => {
  const b = newBurst()
  assert.equal(addReaction(b, r(A, "🔥", 0), 10001), false)
  assert.equal(addReaction(b, r(A, "🔥", 5000), 10001), true)
  assert.equal(addReaction(b, r(B, "😂", 0, { mine: true }), 20000), true)
  assert.equal(liveBubbles(b, 20000).find(x => x.emoji === "😂").mine, true)
})

test("the send throttle: one tap per 300 ms goes out", () => {
  const ok = sendGate()
  assert.deepEqual([0, 100, 299, 300, 500, 600].map(ok), [true, false, false, true, false, true])
})

test("the quick bar: your default first, 6 in all, no repeats", () => {
  assert.deepEqual(quickBar("❤️"), ["❤️", "🔥", "😂", "👏", "😮", "🎉"], "❤️ is in the list already: 🎉 fills in")
  assert.deepEqual(quickBar("🚀"), ["🚀", "🔥", "😂", "👏", "❤️", "😮"])
})

test("room payload: {\"e\":emoji} on nv.reaction, at most 64 bytes; anything else is dropped", () => {
  const bytes = encodeRoomReaction("🔥")
  assert.equal(new TextDecoder().decode(bytes), '{"e":"🔥"}')
  assert.equal(decodeRoomReaction(bytes, REACTION_TOPIC), "🔥")
  assert.equal(decodeRoomReaction(bytes, "flotilla.chat"), null, "another topic")
  assert.equal(decodeRoomReaction(bytes, undefined), null)
  const enc = s => new TextEncoder().encode(s)
  assert.equal(decodeRoomReaction(enc(JSON.stringify({ e: "🔥", pad: "x".repeat(60) })), REACTION_TOPIC), null, "over 64 bytes")
  assert.equal(decodeRoomReaction(enc('{"e":"<img src=x>"}'), REACTION_TOPIC), null, "not an emoji")
  assert.equal(decodeRoomReaction(enc("🔥"), REACTION_TOPIC), null, "not JSON")
  assert.equal(decodeRoomReaction(new Uint8Array([0xff, 0xfe]), REACTION_TOPIC), null, "not UTF-8")
  assert.equal(encodeRoomReaction("hello"), null)
})

// A faked livekit-client room with named events, so DataReceived is its own handler.
function fakeLivekit() {
  const made = []
  const RoomEvent = Object.fromEntries(["TrackPublished", "TrackSubscribed", "TrackUnsubscribed", "ParticipantConnected", "ParticipantDisconnected", "ActiveSpeakersChanged", "DataReceived", "Disconnected"].map(k => [k, k]))
  class Room {
    constructor() { this.handlers = {}; this.remoteParticipants = new Map(); this.sent = []; made.push(this)
      this.localParticipant = { setMicrophoneEnabled: async () => {}, publishData: async (data, opts) => { this.sent.push({ data, opts }) } } }
    on(name, f) { this.handlers[name] = f; return this }
    async connect() {}
    async disconnect() {}
  }
  return { made, mod: { Room, RoomEvent, Track: { Kind: { Audio: "audio" } } } }
}
const ref = groupRef("wss://pyramid.example", "talk").ref

test("room: react() sends reliable data on nv.reaction and shows it here; others' packets map to their pubkey", async () => {
  const lk = fakeLivekit()
  const got = []
  const off = onRoomReaction(x => got.push(x))
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: { serverUrl: "wss://lk.example", token: "t", identity: `${A}:r1`, canPublish: true }, ref, account: A })
  const room = lk.made[0]
  assert.equal(await h.react("🔥"), true)
  assert.equal(room.sent.length, 1)
  assert.deepEqual(room.sent[0].opts, { reliable: true, topic: "nv.reaction" })
  assert.equal(decodeRoomReaction(room.sent[0].data, "nv.reaction"), "🔥")
  assert.equal(got[0].from, A); assert.equal(got[0].mine, true)
  assert.equal(await h.react("not an emoji"), false); assert.equal(room.sent.length, 1)
  room.handlers.DataReceived(encodeRoomReaction("😂"), { identity: `${B}:r2` }, 0, "nv.reaction")
  room.handlers.DataReceived(encodeRoomReaction("😂"), { identity: `${B}:r2` }, 0, "other.topic")
  room.handlers.DataReceived(encodeRoomReaction("😂"), undefined, 0, "nv.reaction") // from the server: nobody to name
  room.handlers.DataReceived(encodeRoomReaction("😂"), { identity: "not-a-key" }, 0, "nv.reaction")
  assert.deepEqual(got.slice(1).map(x => [x.from, x.emoji, x.mine]), [[B, "😂", false]])
  off(); await h.leave()
  assert.equal(currentRoom(), null)
})

test("room: a listen-only pass sends nothing", async () => {
  const lk = fakeLivekit()
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: { serverUrl: "wss://lk.example", token: "t", identity: `${A}:r1`, canPublish: false }, ref, account: A })
  assert.equal(await h.react("🔥"), false); assert.equal(lk.made[0].sent.length, 0)
  await h.leave()
})

// Streams: throwaway keys only.
const hostSk = generateSecretKey(), host = getPublicKey(hostSk)
const fanSk = generateSecretKey(), fan = getPublicKey(fanSk)
const stream = { address: `30311:${host}:show`, host, author: host, chatRelays: [] }
const sign = (t, sk = fanSk) => finalizeEvent(t, sk)

test("stream: the kind 7 carries a/p/k on the 30311, the emoji as content, no proof of work", () => {
  const t = reactionTemplate(stream, "🔥", 1000)
  assert.equal(t.kind, 7); assert.equal(t.content, "🔥"); assert.equal(t.created_at, 1000)
  assert.deepEqual(t.tags.map(x => x.slice(0, 2)), [["a", stream.address], ["p", host], ["k", "30311"]])
  assert.ok(!t.tags.some(x => x[0] === "nonce"))
  assert.deepEqual(reactionFilter(stream, 940), { kinds: [7], "#a": [stream.address], since: 940, limit: 50 })
})

test("stream: a reaction is accepted only signed, for this stream, one emoji, within 60 s, and not from a hidden person", () => {
  const now = 10000
  const ok = sign(reactionTemplate(stream, "🔥", now - 5))
  const row = reactionRow(ok, stream.address, { now })
  assert.deepEqual(row, { id: ok.id, from: fan, emoji: "🔥", at: (now - 5) * 1000, mine: false })
  assert.equal(reactionRow(ok, stream.address, { now, me: fan }).mine, true)
  assert.equal(reactionRow({ ...ok, content: "😂" }, stream.address, { now }), null, "content changed after signing")
  assert.equal(reactionRow(ok, `30311:${host}:other`, { now }), null, "another stream")
  assert.equal(reactionRow(sign(reactionTemplate(stream, "great", now)), stream.address, { now }), null, "not an emoji")
  assert.equal(reactionRow(sign(reactionTemplate(stream, "🔥", now - REACTION_SLACK_S - 1)), stream.address, { now }), null, "too old")
  assert.equal(reactionRow(sign(reactionTemplate(stream, "🔥", now + REACTION_SLACK_S + 1)), stream.address, { now }), null, "from the future")
  assert.equal(reactionRow(ok, stream.address, { now, hidden: new Set([fan]) }), null, "blocked or muted")
  const stale = sign(reactionTemplate(stream, "🔥", now - 11))
  assert.equal(reactionRow({ ...stale, sig: "00".repeat(64) }, stream.address, { now }), null, "older than 10 s: dropped before the signature check")
  assert.equal(reactionRow(stale, stream.address, { now, me: fan }).mine, true, "your own still comes back")
  assert.equal(reactionRow(sign({ ...reactionTemplate(stream, "🔥", now), kind: 1311 }), stream.address, { now }), null, "a chat line")
})

test("stream: its own subscription from a minute ago, let go while hidden, reopened from now", () => {
  const subs = []
  const pool = { subscribeMany: (relays, filter, h) => { const s = { relays, filter, h, closed: false, close() { this.closed = true } }; subs.push(s); return s } }
  let vis = "visible", listener = null
  const doc = { get visibilityState() { return vis }, addEventListener: (_, f) => { listener = f }, removeEventListener: () => { listener = null } }
  const seen = []
  const close = openReactionFeed({ pool, relays: ["wss://chat.example"], stream, onEvent: ev => seen.push(ev), doc, now: () => 5000 })
  assert.deepEqual(subs[0].filter, { kinds: [7], "#a": [stream.address], since: 4940, limit: 50 })
  subs[0].h.onevent({ id: "x" }); assert.equal(seen.length, 1)
  vis = "hidden"; listener(); assert.equal(subs[0].closed, true)
  vis = "visible"; listener(); assert.equal(subs[1].filter.since, 5000, "backlog never floats, so from now")
  close(); assert.equal(subs[1].closed, true); assert.equal(listener, null)
})

test("wiring: the room has the bar (not for listen-only) and the overlay; the stream floats them over the video, never in the chat", () => {
  const room = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
  assert.match(room, /\{!view\.listenOnly && <ReactionBar onPick=\{react\}/)
  assert.match(room, /<ReactionOverlay bubbles=\{reactions\.bubbles\}/)
  assert.match(room, /if \(reactions\.allow\(\)\) currentRoom\(\)\?\.react\(e\)/)
  const screen = readFileSync(new URL("../src/readers/LiveScreen.jsx", import.meta.url), "utf8")
  assert.match(screen, /<LiveVideo stream=\{s\} link=\{link\} \/>\n\s*<ReactionOverlay bubbles=\{reactions\.bubbles\} faceOk=\{reactions\.faceOk\} \/>/)
  const chat = readFileSync(new URL("../src/readers/LiveChat.jsx", import.meta.url), "utf8")
  assert.doesNotMatch(chat, /<ReactionOverlay/, "never in the chat column")
  assert.match(chat, /aria-label="React to this stream"/)
  const live = readFileSync(new URL("../src/readers/live.js", import.meta.url), "utf8")
  assert.match(live, /chatFilter = \(s, since\) => \(\{ kinds: \[CHAT_KIND, 9735\]/, "the chat's REQ stays as it was")
})

test("a fresh-key flood stays bounded: memory, and at most 20 a second from everyone; yours always go", () => {
  const b = newBurst()
  let shown = 0
  for (let i = 0; i < 5000; i++) {
    const now = i * 10 // 100 a second
    if (addReaction(b, { id: `f${i}`, from: `k${i}`, emoji: "🔥", at: now }, now)) shown++
    if (i % 3 === 0) addReaction(b, { id: `old${i}`, from: `o${i}`, emoji: "🔥", at: now - 20000 }, now) // backlog path
  }
  assert.ok(b.seen.size <= REACTIONS.memoryMax + 1, `seen ${b.seen.size}`)
  assert.ok(b.senders.size <= REACTIONS.memoryMax + 1, `senders ${b.senders.size}`)
  assert.ok(shown <= 50 * REACTIONS.burstMax + REACTIONS.burstMax, `shown ${shown}`)
  assert.equal(addReaction(b, { id: "me1", from: "me", emoji: "🔥", at: 49990, mine: true }, 49990), true, "your own tap is never capped")
})
