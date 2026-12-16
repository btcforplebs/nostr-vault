// Group audio G5: what the voice bar and the room show (their pure parts), and that joining asks with the account's
// signer and loads livekit-client only then. The engine side is in groups-voice.test.mjs.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { groupRef } from "../src/net/group-ref.js"
import { currentRoom, voiceNet } from "../src/net/groups-voice.js"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { voiceBarLine, inVoice } = await import("../src/components/GroupVoiceBar.jsx")
const { roomView, enterVoiceRoom } = await import("../src/screens/GroupVoiceRoom.jsx")

const ref = groupRef("wss://pyramid.example", "talk").ref
const other = groupRef("wss://pyramid.example", "elsewhere").ref
const p = c => c.repeat(64)

test("no bar unless the relay's 39000 says there is a room", () => {
  assert.equal(voiceBarLine(null, ref, null), null)
  assert.equal(voiceBarLine({ voice: null }, ref, null), null)
  assert.equal(voiceBarLine({ voice: { hasRoom: false } }, ref, null), null)
})

test("the bar: who is in it from the 39004, at most five faces, Join; Open when this page is in this room", () => {
  const here = ["1", "2", "3", "4", "5", "6", "7"].map(p)
  assert.deepEqual(voiceBarLine({ voice: { hasRoom: true }, voiceHere: null }, ref, null),
    { label: "Voice room", faces: [], more: 0, inRoom: false }, "no 39004 yet: who is in it is unknown, not nobody")
  assert.deepEqual(voiceBarLine({ voice: { hasRoom: true }, voiceHere: [] }, ref, null),
    { label: "Voice room, nobody in it", faces: [], more: 0, inRoom: false }, "the relay's own empty 39004")
  const l = voiceBarLine({ voice: { hasRoom: true }, voiceHere: here }, ref, null)
  assert.equal(l.label, "7 in the voice room"); assert.equal(l.faces.length, 5); assert.equal(l.more, 2)
  const room = { ref, phase: "live", here: [p("a"), p("b")] }
  assert.deepEqual(voiceBarLine({ voice: { hasRoom: true }, voiceHere: [] }, ref, room),
    { label: "You're in the voice room with 1 other", faces: [p("a"), p("b")], more: 0, inRoom: true })
  assert.equal(voiceBarLine({ voice: { hasRoom: true }, voiceHere: [] }, other, room).inRoom, false, "another group's room")
  assert.equal(voiceBarLine({ voice: { hasRoom: true } }, ref, { ...room, phase: "left" }).inRoom, false)
})

test("the presence strip's In voice: the 39004's people, or the live room's once this page is in it; none without a room", () => {
  assert.deepEqual(inVoice({ voice: { hasRoom: false }, voiceHere: [p("a")] }, ref, null), [])
  assert.deepEqual(inVoice({ voice: { hasRoom: true }, voiceHere: null }, ref, null), [])
  assert.deepEqual(inVoice({ voice: { hasRoom: true }, voiceHere: [p("a")] }, ref, null), [p("a")])
  const room = { ref, phase: "live", here: [p("b"), p("c")] }
  assert.deepEqual(inVoice({ voice: { hasRoom: true }, voiceHere: [p("a")] }, ref, room), [p("b"), p("c")])
  assert.deepEqual(inVoice({ voice: { hasRoom: true }, voiceHere: [p("a")] }, other, room), [p("a")], "in another group's room")
})

test("the group chat: Join sits in the header beside Info, the Join bar is gone, Active recently is under the header", () => {
  const src = readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  const head = src.slice(src.indexOf("<header"), src.indexOf("</header>"))
  assert.match(head, /<GroupVoiceJoin [^>]*onOpen=\{openVoice\}/)
  // The Linux window (no WebRTC) opens the room in the browser from the Join tap itself (voice-handoff.test.mjs).
  assert.match(src, /const openVoice = \(\) => \{ if \(voiceNeedsBrowser\(\)\) openVoiceInBrowser\(ref\); setVoiceJoin\(true\); setVoice\(true\) \}/)
  assert.ok(head.indexOf("<GroupVoiceJoin") < head.indexOf('{info ? "Chat" : "Info"}'), "Join, then Info, at the top right")
  assert.doesNotMatch(src, /GroupVoiceBar /)
  assert.match(src, /<GroupPresenceStrip st=\{st\} groupRef=\{ref\} active=\{active\}/)
})

test("the room grid: ♪ by whoever plays music, ours from `music`, theirs from now-playing; the room draws RoomMusic", () => {
  const room = { ref, phase: "live", here: [p("a"), p("b"), p("c")], speakers: [], canPublish: true, muted: true, reason: "", account: p("a"),
    music: { link: "", title: "x" }, nowPlaying: [{ from: p("b"), link: "https://x.example/b.mp3", at: 1 }] }
  assert.deepEqual(roomView(room, ref).people.map(x => x.music), [true, true, false])
  assert.deepEqual(roomView({ ...room, music: null, nowPlaying: [] }, ref).people.map(x => x.music), [false, false, false])
  const src = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
  assert.match(src, /<RoomMusic ctx=\{ctx\} room=\{room\} listenOnly=\{view\.listenOnly\} blocked=\{blocked\} \/>/)
})

test("the room: listen-only has no Unmute; speakers are marked; another group's room isn't shown", () => {
  const room = { ref, phase: "live", here: [p("a"), p("b")], speakers: [p("b")], canPublish: false, muted: true, reason: "" }
  const v = roomView(room, ref)
  assert.equal(v.listenOnly, true); assert.equal(v.muted, true)
  assert.deepEqual(v.people, [{ pubkey: p("a"), speaking: false, micOff: false, mine: false, music: false, href: `#/profile/${p("a")}`, face: false }, { pubkey: p("b"), speaking: true, micOff: false, mine: false, music: false, href: `#/profile/${p("b")}`, face: false }],
    "no trust given: nobody's own picture")
  assert.equal(roomView(room, other), null)
  assert.equal(roomView({ ...room, phase: "left" }, ref), null)
  assert.equal(roomView({ ...room, phase: "failed", reason: "Couldn't connect to the voice room." }, ref).failed, "Couldn't connect to the voice room.")
})

test("joining: the account signs, livekit-client loads only after a pass, a read-only account loads nothing", async () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  const ctx = { session: { pubkey: pk, method: "nip07" }, signer: { signEvent: async t => finalizeEvent(t, sk) } }
  let loads = 0
  voiceNet.fetch = async () => ({ status: 403, text: async () => "not allowed to access livekit for this group" })
  assert.equal(await enterVoiceRoom(ctx, ref, { loadLivekit: async () => { loads++ } }), "Not allowed to access livekit for this group")
  assert.equal(loads, 0)
  assert.equal(await enterVoiceRoom({ session: { pubkey: pk, method: "readonly" }, signer: ctx.signer }, ref, { loadLivekit: async () => { loads++ } }),
    "This account can't sign, so it can't join voice rooms.")
  assert.equal(loads, 0)
  const claims = Buffer.from(JSON.stringify({ sub: pk + ":ab", video: { canPublish: false } })).toString("base64url")
  voiceNet.fetch = async () => ({ status: 200, text: async () => JSON.stringify({ server_url: "wss://lk.example", participant_token: `h.${claims}.s` }) })
  class Room { constructor() { this.remoteParticipants = new Map(); this.localParticipant = { setMicrophoneEnabled: async () => { throw new Error("listen-only must not open the mic") } } }
    on() { return this } async connect() {} async disconnect() {} }
  const livekit = { Room, RoomEvent: {}, Track: { Kind: { Audio: "audio" } } }
  assert.equal(await enterVoiceRoom(ctx, ref, { loadLivekit: async () => { loads++; return livekit } }), null)
  assert.equal(loads, 1)
  assert.equal(currentRoom().state.canPublish, false); assert.equal(currentRoom().state.muted, true)
  await currentRoom().leave()
})

test("the room: a tap on a person opens their profile; the face never opens a live stream mid-call", () => {
  const v = roomView({ ref, phase: "live", here: [p("a")], speakers: [], canPublish: true, muted: false, reason: "" }, ref)
  assert.equal(v.people[0].href, `#/profile/${p("a")}`, "the same link a note's author uses")
  const src = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
  assert.match(src, /<a class="author-link" href=\{p\.href\}><span class="group-voice-tile">\{p\.face \? <Avatar pubkey=\{p\.pubkey\} size=\{40\} liveTap=\{false\} \/> : <GroupDisc name=\{name\} picture=\{groupPicture\} size=\{40\} \/>\}\{reactions\.faces\.has\(p\.pubkey\) \? <FaceReaction key=\{reactions\.faces\.get\(p\.pubkey\)\.key\} r=\{reactions\.faces\.get\(p\.pubkey\)\} load=\{p\.face\} \/> : p\.micOff && <MicOff mine=\{p\.mine\} \/>\}<\/span><AuthorName pubkey=\{p\.pubkey\} \/><\/a>/)
})

test("the room grid: a person outside your web gets the group's picture, not theirs (voice room plan §6)", () => {
  const room = { ref, phase: "live", here: [p("a"), p("b"), p("c")], speakers: [], canPublish: true, muted: false, reason: "" }
  const v = roomView(room, ref, { me: p("c"), follows: [], trusted: new Set([p("a")]), blocked: new Set(), blocksLoaded: true })
  assert.deepEqual(v.people.map(x => x.face), [true, false, true], "your web, a stranger, you")
  const src = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
  assert.match(src, /\{p\.face \? <Avatar pubkey=\{p\.pubkey\} size=\{40\} liveTap=\{false\} \/> : <GroupDisc name=\{name\} picture=\{groupPicture\} size=\{40\} \/>\}/)
})

test("the room grid: everyone whose microphone is off wears the muted mark, ours red (Apple #3293)", () => {
  const room = { ref, phase: "live", here: [p("c"), p("a"), p("b")], speakers: [], micOn: [p("a")], canPublish: true, muted: true, reason: "", account: p("c") }
  const v = roomView(room, ref)
  assert.deepEqual(v.people.map(x => [x.micOff, x.mine]), [[true, true], [false, false], [true, false]], "you muted, a talking-ready, b's mic off")
  assert.deepEqual(roomView({ ...room, muted: false }, ref).people.map(x => x.micOff), [false, false, true], "unmuting clears only your mark")
  assert.deepEqual(roomView({ ...room, micOn: undefined, muted: false }, ref).people.map(x => x.micOff), [false, false, false], "no mic state: nobody else is marked")
  const src = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
  assert.match(src, /role="img" aria-label="muted"/, "screen readers hear it")
  const css = readFileSync(new URL("../src/styles/group-voice.css", import.meta.url), "utf8")
  assert.match(css, /\.group-voice-mic-off\.mine \{ color: #fff; background: #ff3b30; \}/)
})
