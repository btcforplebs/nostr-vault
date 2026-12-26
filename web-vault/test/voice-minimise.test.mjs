// Web twin of Apple #3288 (voice minimise): closing a group's chat keeps its voice room live, and the app-wide mini bar
// carries the mic, Back to room and Leave. The room controller is faked (livekit-client's shape), as in
// groups-voice.test.mjs; no relay, no microphone.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { groupRef } from "../src/net/group-ref.js"
import { currentRoom, joinVoiceRoom, leaveVoiceRoomUnlessAccount } from "../src/net/groups-voice.js"
import { askRoomOpen, foldedVoice, miniBarLine, miniBarStatus, roomChatHash, takeRoomOpen, speakerPick, voiceFaceShown, SPEAKER } from "../src/net/voice-minimise.js"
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
  assert.deepEqual(miniBarLine(live, null), { key, name: "Runners", connecting: false, mic: "mute", count: 1 })
  assert.equal(miniBarLine(live, key), null, "its own chat is the screen: the chat has the room's controls")
  assert.equal(miniBarLine(live, "wss://pyramid.example'other").mic, "mute", "another group's chat still shows it")
  assert.equal(miniBarLine({ ...live, muted: true }).mic, "unmute")
  assert.equal(miniBarLine({ ...live, canPublish: false }).mic, null, "listen-only: no mic button")
  assert.deepEqual(miniBarLine({ ...live, phase: "connecting" }), { key, name: "Runners", connecting: true, mic: null, count: 1 })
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
  assert.match(chat, /const \[voice, setVoice\] = useState\(\(\) => takeRoomOpen\(key\) \|\| voiceJoin\)/)
  assert.doesNotMatch(chat, /\(\) => \(\) => \{ leaveVoiceRoomOf/)
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /<FloatingPlayer \/>\n\s*<GroupVoiceMiniBar ctx=\{ctx\} account=\{session\.pubkey\} \/>/)
  const bar = readFileSync(new URL("../src/components/GroupVoiceMiniBar.jsx", import.meta.url), "utf8")
  assert.match(bar, /askRoomOpen\(line\.key\); location\.hash = roomChatHash\(room\.ref\)/)
  assert.match(bar, /currentRoom\(\)\?\.setMuted\(line\.mic === "mute"\)/)
  assert.doesNotMatch(bar, /currentRoom\(\)\?\.leave\(\)/, "Leave is in the room, not on the mini bar")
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
  const hook = readFileSync(new URL("../src/components/VoiceTalkers.jsx", import.meta.url), "utf8")
  assert.match(hook, /if \(t\?\.wakeIn == null\) return/, "the talkers hook wakes only when a hold or dwell ends")
  assert.doesNotMatch(bar, /group-voice-mini-dot/, "the dot is now the circle")
})

// ---- Who is talking, by name and face (Logen 1ec19747); Apple GroupVoiceTalkersTests has the same cases ----
import { talkersPick, talkerFaces, talkingLine, MAX_TALKER_FACES } from "../src/net/voice-minimise.js"
{
  const A = "a".repeat(64), B = "b".repeat(64), D = "e1".repeat(32), S = "f".repeat(64)
  const room = [me, A, B, D, S]
  const run = steps => { let last = null; return steps.map(([now, speakers, here = room]) => (last = talkersPick({ speakers, here, me, now, last }))) }
  const names = { [A]: "Alice", [B]: "Bob", [D]: "Dan", [S]: "Eve" }
  const line = (t, o) => talkingLine(t.talkers.map(pk => names[pk]), o)
  const shows = pk => pk !== S

  test("talkers: nobody says nothing; you are never named", () => {
    const [t] = run([[0, []]])
    assert.deepEqual(t.talkers, []); assert.equal(line(t), null); assert.equal(t.wakeIn, null)
    assert.deepEqual(run([[0, [me, A]]])[0].talkers, [A])
    assert.equal(line(run([[0, [me]]])[0]), null)
  })

  test("talkers: the lead is the circle's pick (sticky), then who started first", () => {
    const [, t] = run([[0, [A]], [500, [B, A]]])
    assert.equal(t.pick.shown, A); assert.deepEqual(t.talkers, [A, B])
    assert.equal(line(t), "Alice and Bob are talking")
  })

  test("talkers: breaths don't flicker; quiet for the whole hold drops them", () => {
    const ts = run([[0, [A, B]], [400, [A]], [1900, [A]], [SPEAKER.holdMs, [A]]])
    assert.deepEqual(ts[1].talkers, [A, B]); assert.deepEqual(ts[2].talkers, [A, B]); assert.deepEqual(ts[3].talkers, [A])
    assert.equal(ts[1].wakeIn, SPEAKER.holdMs - 400, "wakes when Bob's hold ends")
  })

  test("talkers: order stays while taking turns; leaving drops at once", () => {
    const ts = run([[0, [A]], [200, [B]], [400, [D, B]], [600, [D]]])
    assert.deepEqual(ts[3].talkers, [A, B, D]); assert.equal(line(ts[3]), "Alice, Bob and Dan are talking")
    assert.deepEqual(run([[0, [A, B]], [300, [A], [me, A]]])[1].talkers, [A])
  })

  test("talkers: lines for 1, 2, 3, 4+ and the short bar form", () => {
    assert.equal(talkingLine(["Alice"]), "Alice is talking")
    assert.equal(talkingLine(["Alice", "Bob", "Dan", "Eve"]), "Alice, Bob and 2 others are talking")
    assert.equal(talkingLine(["Alice", "Bob"], { short: true }), "Alice and Bob are talking")
    assert.equal(talkingLine(["Alice", "Bob", "Dan"], { short: true }), "Alice and 2 others are talking")
  })

  test("talkers: a stranger is named but gets no face; faces cap at 3", () => {
    const [t] = run([[0, [S]]])
    assert.equal(line(t), "Eve is talking"); assert.deepEqual(talkerFaces(t.talkers, shows), [])
    const [all] = run([[0, [S, A, B, D]]])
    assert.equal(MAX_TALKER_FACES, 3)
    assert.deepEqual(talkerFaces(all.talkers, shows).length, 3)
    assert.ok(!talkerFaces(all.talkers, shows).includes(S))
  })

  test("the mini bar and the room show the talkers with the shared helper", () => {
    const bar = readFileSync(new URL("../src/components/GroupVoiceMiniBar.jsx", import.meta.url), "utf8")
    const roomSrc = readFileSync(new URL("../src/screens/GroupVoiceRoom.jsx", import.meta.url), "utf8")
    for (const src of [bar, roomSrc]) { assert.match(src, /useTalkers\(/); assert.match(src, /<TalkingFaces/) }
    assert.match(bar, /lineFor\(talkers, true\)/, "the narrow bar uses the short line")
  })
}

test("mini bar second line, as Apple GroupVoiceInRoomBar.status: mic state and headcount (you count)", () => {
  const live = { phase: "live", ref, name: "Runners", canPublish: true, muted: false, here: ["a", "b", "c", "a"] }
  assert.equal(miniBarLine(live).count, 3, "unique people")
  assert.equal(miniBarStatus(miniBarLine(live)), "Mic on · 3 in the room")
  assert.equal(miniBarStatus(miniBarLine({ ...live, muted: true })), "Muted · 3 in the room")
  assert.equal(miniBarStatus(miniBarLine({ ...live, here: [] })), "Mic on · 1 in the room", "the room list not in yet: you")
  assert.equal(miniBarStatus(miniBarLine({ ...live, canPublish: false })), "Listening")
  assert.equal(miniBarStatus(miniBarLine({ ...live, phase: "connecting" })), "Joining voice room…")
  assert.equal(miniBarStatus(null), "")
})

test("folded tab bar voice circle, as Apple collapsedTap/collapsedLabel: tap mutes, else opens; none outside a room", () => {
  const live = { phase: "live", ref, name: "Runners", canPublish: true, muted: false }
  assert.equal(foldedVoice(null), null)
  assert.equal(foldedVoice({ ...live, phase: "left" }), null)
  assert.equal(foldedVoice({ ...live, phase: "failed" }), null)
  assert.deepEqual(foldedVoice(live), { key, name: "Runners", tap: "mute", connecting: false, muted: false, listen: false, label: "Mute" })
  assert.equal(foldedVoice({ ...live, muted: true }).label, "Unmute")
  assert.equal(foldedVoice({ ...live, muted: true }).muted, true)
  const listen = foldedVoice({ ...live, canPublish: false, muted: true })
  assert.equal(listen.tap, "open"); assert.equal(listen.label, "Open the voice room"); assert.equal(listen.listen, true); assert.equal(listen.muted, false)
  const joining = foldedVoice({ ...live, phase: "connecting" })
  assert.equal(joining.tap, "open"); assert.equal(joining.connecting, true)
})

test("wiring: the mini bar has the mic, no Leave, and a hold opens the emoji bar; the folded bar carries Open room then Leave", () => {
  const bar = readFileSync(new URL("../src/components/GroupVoiceMiniBar.jsx", import.meta.url), "utf8")
  assert.match(bar, /aria-label=\{line\.mic === "mute" \? "Mute" : "Unmute"\}/)
  assert.doesNotMatch(bar, /Leave the voice room|<PhoneDownIcon \/>|\.leave\(\)/, "no end/leave button on the mini bar (Logen go e11876a8)")
  assert.match(bar, /class="group-voice-mini-open" \{\.\.\.hold\.press\}/, "the hold lives on the bar itself")
  assert.match(bar, /\{hold\.picking && <MiniReactBar onClose=\{hold\.close\} \/>\}/)
  assert.match(bar, /useHoldToReact\(!!line\?\.mic && !line\.connecting && room\?\.phase === "live"/, "listen-only and joining get no emoji bar")
  assert.match(bar, /if \(gate\.current\(Date\.now\(\)\)\) currentRoom\(\)\?\.react\(e\)/)
  assert.match(bar, /aria-label=\{`Open the voice room, /)
  const tabs = readFileSync(new URL("../src/components/TabBar.jsx", import.meta.url), "utf8")
  assert.match(tabs, /<div class="tabs-fold"[^>]*>\n\s*<VoiceFoldedMic ctx=\{ctx\} \/>/)
  const mic = readFileSync(new URL("../src/components/VoiceFoldedMic.jsx", import.meta.url), "utf8")
  assert.ok(mic.indexOf(">Open room<") > 0 && mic.indexOf(">Open room<") < mic.indexOf(">Leave<"), "Open room, then Leave")
  assert.match(mic, /holdHandlers\(/, "hold or right-click opens the menu")
  assert.match(mic, /currentRoom\(\)\?\.setMuted\(!room\.muted\)/)
})
