// A voice room whose sound the browser refuses to start says so, and any tap starts it (web bug hunt 2026-12-22).
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { getPublicKey, generateSecretKey } from "nostr-tools/pure"
import { currentRoom, joinVoiceRoom } from "../src/net/groups-voice.js"
import { groupRef } from "../src/net/group-ref.js"
const { GroupVoiceRoom } = await import("../src/screens/GroupVoiceRoom.jsx")

const me = getPublicKey(generateSecretKey()), ref = groupRef("wss://groups.test", "study").ref
const on = {}
document.addEventListener = (t, f) => { (on[t] ??= new Set()).add(f) }
document.removeEventListener = (t, f) => { on[t]?.delete(f) }
/** livekit-client as it behaves on an iPhone: `play()` refused until a tap calls startAudio. */
class Room {
  handlers = {}; remoteParticipants = new Map(); localParticipant = {}; canPlaybackAudio = true; started = 0
  on(name, fn) { this.handlers[name] = fn; return this }
  async connect() {} async disconnect() {}
  refuse() { this.canPlaybackAudio = false; this.handlers.audioPlaybackChanged(false) }
  async startAudio() { this.started++; this.canPlaybackAudio = true; this.handlers.audioPlaybackChanged(true) }
}
const livekit = { Room, RoomEvent: { AudioPlaybackStatusChanged: "audioPlaybackChanged", Disconnected: "d" }, Track: { Kind: { Audio: "audio" } } }
const join = () => joinVoiceRoom({ livekit, creds: { serverUrl: "wss://lk.example", token: "t", identity: me + ":ab", canPublish: true }, ref, account: me })
const props = { ctx: { session: { pubkey: me }, account: { follows: [], relays: { read: [], write: [] } } }, groupRef: ref, name: "Study", onClose() {} }

test("the room says the sound is held back, and its button turns it on", async () => {
  const h = await join(), c = await draw(GroupVoiceRoom, props)
  assert.doesNotMatch(c.text(), /holding back the sound/)
  h.room.refuse(); await settle(); assert.match(c.text(), /holding back the sound/)
  await c.press("Turn On Sound"); assert.equal(h.room.started, 1); assert.doesNotMatch(c.text(), /holding back the sound/)
  c.unmount(); await h.leave()
})

test("any tap turns it on, once; leaving stops listening for one", async () => {
  const h = await join(), taps = () => on.click?.size ?? 0, before = taps()
  h.room.refuse(); assert.equal(taps(), before + 1)
  for (const f of [...on.click]) f({}); await settle()
  assert.equal(h.room.started, 1); assert.equal(taps(), before); assert.equal(h.state.silent, false)
  h.room.refuse(); await h.leave(); assert.equal(taps(), before); assert.equal(currentRoom(), null)
})
