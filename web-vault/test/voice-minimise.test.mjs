// Web twin of Apple #3288 (voice minimise): closing a group's chat keeps its voice room live, and the app-wide mini bar
// carries the mic, Back to room and Leave. The room controller is faked (livekit-client's shape), as in
// groups-voice.test.mjs; no relay, no microphone.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { groupRef } from "../src/net/group-ref.js"
import { currentRoom, joinVoiceRoom, leaveVoiceRoomUnlessAccount } from "../src/net/groups-voice.js"
import { askRoomOpen, miniBarLine, roomChatHash, takeRoomOpen, speakerPick, voiceFaceShown, SPEAKER } from "../src/net/voice-minimise.js"
import { groupKey } from "../src/net/group-ref.js"

const ref = groupRef("wss://pyramid.example", "talk").ref
const key = groupKey(ref)
const me = "c".repeat(64), them = "d".repeat(64)

function fakeLivekit() {
  const made = []
  class Room {
    constructor() { this.handlers = {}; this.remoteParticipants = new Map(); this.mic = []; this.disconnected = 0; made.push(this)
      this.localParticipant = { setMicrophoneEnabled: async on => { this.mic.push(on) } } }
    on(n, f) { this.handlers[n] = f; return this }
    async connect() {}
    async disconnect() { this.disconnected++ }
  }
  return { made, mod: { Room, RoomEvent: {}, Track: { Kind: { Audio: "audio" } } } }
}
const creds = (canPublish = true) => ({ serverUrl: "wss://lk.example", token: "t", identity: me, canPublish })

test("the mini bar: none without a live room or on that room's own chat; the mic follows mute; listen-only has none", () => {
  assert.equal(miniBarLine(null), null)
  const live = { phase: "live", ref, name: "Runners", canPublish: true, muted: false }
  assert.deepEqual(miniBarLine(live, null), { key, name: "Runners", connecting: false, mic: "mute" })
  assert.equal(miniBarLine(live, key), null, "its own chat is the screen: the chat has the room's controls")
  assert.equal(miniBarLine(live, "wss://pyramid.example'other").mic, "mute", "another group's chat still shows it")
  assert.equal(miniBarLine({ ...live, muted: true }).mic, "unmute")
  assert.equal(miniBarLine({ ...live, canPublish: false }).mic, null, "listen-only: no mic button")
  assert.deepEqual(miniBarLine({ ...live, phase: "connecting" }), { key, name: "Runners", connecting: true, mic: null })
  assert.equal(miniBarLine({ ...live, phase: "left" }), null)
  assert.equal(miniBarLine({ ...live, phase: "failed" }), null)
  assert.equal(miniBarLine({ ...live, name: "" }).name, "pyramid.example", "no name: the relay's host")
})

test("Back to room: one ask, taken once, by that group's chat only", () => {
  assert.equal(roomChatHash(ref), `#/group/${encodeURIComponent(key)}`)
  assert.equal(takeRoomOpen(key), false)
  askRoomOpen(key)
  assert.equal(takeRoomOpen("wss://pyramid.example'other"), false, "another chat doesn't open it, and the ask is gone")
  assert.equal(takeRoomOpen(key), false)
  askRoomOpen(key)
  assert.equal(takeRoomOpen(key), true)
  assert.equal(takeRoomOpen(key), false, "taken once")
})

test("the room keeps the group's name and who joined; another account (or signing out) leaves it", async () => {
  const lk = fakeLivekit()
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref, name: "Runners", account: me })
  assert.equal(h.state.name, "Runners"); assert.equal(h.state.account, me)
  await leaveVoiceRoomUnlessAccount(me)
  assert.equal(currentRoom(), h, "the same account stays in")
  await leaveVoiceRoomUnlessAccount(them)
  assert.equal(currentRoom(), null); assert.equal(lk.made[0].disconnected, 1)
  const h2 = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref, name: "Runners", account: me })
  await leaveVoiceRoomUnlessAccount(null)
  assert.equal(h2.state.phase, "left", "signed out")
})

test("wiring: the chat opens the room when asked and no longer leaves it on close; the bar is mounted app-wide", () => {
  const chat = readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  assert.match(chat, /const \[voice, setVoice\] = useState\(\(\) => takeRoomOpen\(key\)\)/)
  assert.doesNotMatch(chat, /\(\) => \(\) => \{ leaveVoiceRoomOf/)
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /<FloatingPlayer \/>\n\s*<GroupVoiceMiniBar ctx=\{ctx\} account=\{session\.pubkey\} \/>/)
  const bar = readFileSync(new URL("../src/components/GroupVoiceMiniBar.jsx", import.meta.url), "utf8")
  assert.match(bar, /askRoomOpen\(line\.key\); location\.hash = roomChatHash\(room\.ref\)/)
  assert.match(bar, /currentRoom\(\)\?\.setMuted\(line\.mic === "mute"\)/)
  assert.match(bar, /currentRoom\(\)\?\.leave\(\)/)
  const room = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
  assert.match(room, /joinVoiceRoom\(\{ livekit, creds: r\.creds, ref, name, account \}\)/)
  assert.match(room, /onClick=\{onClose\}>Minimize<\/button>/, "the header says Minimize, like Apple")
  assert.doesNotMatch(room, /Back to chat/)
})

// Voice room plan §6: the mini circle shows whoever is talking. Apple and Android copy these numbers and these cases.
const A = "a".repeat(64), B = "b".repeat(64)
const run = steps => {
  let last = null
  return steps.map(([now, speakers, here = [me, A, B]]) => (last = speakerPick({ speakers, here, me, now, last })))
}

test("the circle's numbers, written once for all three apps", () => {
  assert.deepEqual({ ...SPEAKER }, { dwellMs: 1500, handoverMs: 600, holdMs: 2000, fadeMs: 200 })
})

test("the circle: nobody talking is the group picture; your own face is left out, even when you talk alone", () => {
  assert.equal(speakerPick({ speakers: [], here: [me, A], me, now: 0 }).shown, null)
  assert.equal(speakerPick({ speakers: [me], here: [me, A], me, now: 0 }).shown, null, "you alone: the group picture")
  assert.equal(speakerPick({ speakers: [me, A], here: [me, A], me, now: 0 }).shown, A, "you louder than A: A")
  assert.equal(speakerPick({ speakers: [B, A], here: [me, A, B], me, now: 0 }).shown, B, "first pick: the loudest")
})

test("the circle is sticky: the shown person stays while they talk, even when someone louder starts", () => {
  const r = run([[0, [A]], [100, [B, A]], [5000, [B, A]]])
  assert.deepEqual(r.map(x => x.shown), [A, A, A])
  assert.equal(r[2].since, 0, "still the same turn")
})

test("hand-over: the shown person quiet for 0.6 s with someone else talking, after at least 1.5 s on screen", () => {
  const r = run([[0, [A]], [2000, [B]], [2300, [B]], [2600, [B]]])
  assert.deepEqual(r.map(x => x.shown), [A, A, A, B])
  assert.equal(r[1].wakeIn, 600, "the bar wakes when the hand-over is due")
  const breath = run([[0, [A]], [2000, [B]], [2300, [A, B]], [2900, [B]]])
  assert.deepEqual(breath.map(x => x.shown), [A, A, A, A], "a breath between words doesn't hand over")
})

test("minimum dwell: a new face stays 1.5 s even if they stop at once", () => {
  const r = run([[0, [A]], [100, [B]], [1000, [B]], [1500, [B]]])
  assert.deepEqual(r.map(x => x.shown), [A, A, A, B])
  assert.equal(r[1].wakeIn, 1400)
})

test("hold: nobody talking keeps the last face 2 s, then the group picture; no wake-up while nothing can change", () => {
  const r = run([[0, [A]], [3000, []], [4999, []], [5000, []]])
  assert.deepEqual(r.map(x => x.shown), [A, A, A, null])
  assert.equal(r[1].wakeIn, 2000)
  assert.equal(r[0].wakeIn, null); assert.equal(r[3].wakeIn, null)
})

test("someone who left the room is dropped at once", () => {
  const r = run([[0, [A]], [100, [B], [me, B]], [200, [], [me]]])
  assert.deepEqual(r.map(x => x.shown), [A, B, null])
})

test("whose picture the room may draw: you and your web; strangers, blocked people and an unloaded block list get the group's", () => {
  const trust = { me, follows: [], trusted: new Set([A]), blocked: new Set(), blocksLoaded: true }
  assert.equal(voiceFaceShown(me, trust), true)
  assert.equal(voiceFaceShown(A, trust), true)
  assert.equal(voiceFaceShown(B, trust), false, "outside your web")
  assert.equal(voiceFaceShown(A, { ...trust, blocked: new Set([A]) }), false, "blocked")
  assert.equal(voiceFaceShown(A, { ...trust, blocksLoaded: false }), false, "the block list hasn't loaded: fails closed")
  assert.equal(voiceFaceShown(A, { ...trust, trusted: null, follows: [A] }), true, "the web still loading: your follows")
  assert.equal(voiceFaceShown(null, trust), false)
})

test("the bar draws the pick through the gate, and wakes only when a hold or dwell ends", () => {
  const bar = readFileSync(new URL("../src/components/GroupVoiceMiniBar.jsx", import.meta.url), "utf8")
  assert.match(bar, /const face = pick\.shown && voiceFaceShown\(pick\.shown, trust\) \? getProfile\(pick\.shown\) : null/)
  assert.match(bar, /if \(!pick\?\.wakeIn\) return/)
  assert.doesNotMatch(bar, /group-voice-mini-dot/, "the dot is now the circle")
})
