// Web twin of Apple #3288 (voice minimise): closing a group's chat keeps its voice room live, and the app-wide mini bar
// carries the mic, Back to room and Leave. The room controller is faked (livekit-client's shape), as in
// groups-voice.test.mjs; no relay, no microphone.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { groupRef } from "../src/net/group-ref.js"
import { currentRoom, joinVoiceRoom, leaveVoiceRoomUnlessAccount } from "../src/net/groups-voice.js"
import { askRoomOpen, miniBarLine, roomChatHash, takeRoomOpen } from "../src/net/voice-minimise.js"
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
  assert.match(main, /<FloatingPlayer \/>\n\s*<GroupVoiceMiniBar account=\{session\.pubkey\} \/>/)
  const bar = readFileSync(new URL("../src/components/GroupVoiceMiniBar.jsx", import.meta.url), "utf8")
  assert.match(bar, /askRoomOpen\(line\.key\); location\.hash = roomChatHash\(room\.ref\)/)
  assert.match(bar, /currentRoom\(\)\?\.setMuted\(line\.mic === "mute"\)/)
  assert.match(bar, /currentRoom\(\)\?\.leave\(\)/)
  const room = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
  assert.match(room, /joinVoiceRoom\(\{ livekit, creds: r\.creds, ref, name, account \}\)/)
  assert.match(room, /onClick=\{onClose\}>Minimize<\/button>/, "the header says Minimize, like Apple")
  assert.doesNotMatch(room, /Back to chat/)
})
