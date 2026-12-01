// Calls W3: the screens' words and rules, the call service the screens use, and where the UI is wired in
// (Call buttons in a conversation, the overlay in the app shell, the ring notification, Settings › Calls).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync, readdirSync } from "node:fs"
import { DIRECT_CALL_NOTE, CALLS_NOTE, callStatus, callClock, ringFor, callView } from "../src/components/calls/call-view.js"
import { callNotice } from "../src/components/calls/useCallNotice.js"
import { startCallService, stopCallService, getCall, onCall, placeCall, hangupCall, canCall, toggleMute } from "../src/net/calls/call-service.js"
import { PAGES } from "../src/net/settings.js"
import { NO_MIC } from "../src/net/calls/rtc.js"

const src = p => readFileSync(new URL(`../${p}`, import.meta.url), "utf8")
const ME = "a".repeat(64), PEER = "b".repeat(64)

test("the status line: calling, connecting, a clock once connected, the reason once ended", () => {
  assert.equal(callStatus({ phase: "calling" }), "Calling…")
  assert.equal(callStatus({ phase: "connecting" }), "Connecting…")
  assert.equal(callStatus({ phase: "connected", connectedAt: 0 }, 83_000), "1:23")
  assert.equal(callStatus({ phase: "ended", detail: "Couldn't connect directly. Their network or yours blocks direct calls." }), "Couldn't connect directly. Their network or yours blocks direct calls.")
  assert.equal(callClock(-5), "0:00")
})

test("the ring for an incoming call, the ringback while calling, silence otherwise", () => {
  assert.equal(ringFor("ringing"), "ring"); assert.equal(ringFor("calling"), "ringback")
  for (const p of ["idle", "connecting", "connected", "ended"]) assert.equal(ringFor(p), null)
})

test("which view shows: nothing idle, the incoming call while ringing, the bar only for a minimised live call", () => {
  assert.equal(callView("idle"), null)
  assert.equal(callView("ringing", true), "incoming")
  assert.equal(callView("connected", true), "bar")
  assert.equal(callView("ended", true), "screen", "the reason is shown even if minimised")
  assert.equal(callView("calling", false), "screen")
})

test("the direct-call sentence names the IP and not the home network, on Accept, Calling and Settings", () => {
  assert.match(DIRECT_CALL_NOTE, /internet address \(IP\)/); assert.match(DIRECT_CALL_NOTE, /not your home network/)
  assert.match(CALLS_NOTE, /Only people you follow can ring you/)
  assert.match(src("src/components/calls/IncomingCall.jsx"), /DIRECT_CALL_NOTE/)
  assert.match(src("src/components/calls/CallScreen.jsx"), /DIRECT_CALL_NOTE/)
})

test("a ringing call raises a notification only in a background tab with notifications on", () => {
  const ringing = { phase: "ringing", callType: "video", peer: PEER, callId: "x" }
  assert.deepEqual(callNotice(ringing, { visible: false, allowed: true, nameOf: () => "Bob" }), { title: "Incoming video call", body: "From Bob", tag: "nv:call:x", href: "#/" })
  assert.equal(callNotice(ringing, { visible: true, allowed: true }), null)
  assert.equal(callNotice(ringing, { visible: false, allowed: false }), null)
  assert.equal(callNotice({ ...ringing, phase: "calling" }, { visible: false, allowed: true }), null)
})

class Track { constructor(kind) { this.kind = kind; this.enabled = true; this.readyState = "live" } stop() { this.readyState = "ended" } }
class Stream { constructor(t) { this.t = t } getTracks() { return this.t } getAudioTracks() { return this.t.filter(x => x.kind === "audio") } getVideoTracks() { return this.t.filter(x => x.kind === "video") } }
class PC {
  constructor() { this.senders = [] } addTrack(t) { this.senders.push({ track: t }) } getSenders() { return this.senders }
  async createOffer() { return { type: "offer", sdp: "v=0\r\n" } } async setLocalDescription() {} async setRemoteDescription(d) { this.remoteDescription = d } close() { this.closed = true }
}
const ctxOf = () => ({ session: { method: "nip07", pubkey: ME }, signer: {}, account: { follows: [] } })
const flush = async () => { for (let i = 0; i < 10; i++) await new Promise(r => setTimeout(r, 0)) }

test("the service: a call placed shows calling with the local stream; hangup releases and goes idle; a refused mic is our sentence", async () => {
  const sent = [], seen = []
  const off = onCall(s => seen.push(s.state.phase))
  let deny = false
  const stop = startCallService(ctxOf, ["wss://inbox"], {
    crypto: { decrypt: async () => "" }, send: async (type) => { sent.push(type) }, subscribe: () => ({ close() {} }),
    media: { RTC: PC, getUserMedia: async () => { if (deny) throw new Error("NotAllowedError"); return new Stream([new Track("audio")]) } },
  })
  assert.ok(canCall())
  await placeCall(PEER, "voice"); await flush()
  assert.equal(getCall().state.phase, "calling"); assert.ok(getCall().local); assert.deepEqual(sent, ["offer"])
  toggleMute(); assert.equal(getCall().muted, true); assert.ok(getCall().local.getAudioTracks().every(t => !t.enabled))
  const tracks = getCall().local.getTracks()
  hangupCall(); await flush()
  assert.equal(getCall().state.phase, "ended"); assert.equal(getCall().local, null)
  assert.ok(tracks.every(t => t.readyState === "ended"), "mic stopped")
  deny = true
  stopCallService(); assert.equal(getCall().state.phase, "idle")
  const stop2 = startCallService(ctxOf, ["wss://inbox"], { crypto: { decrypt: async () => "" }, send: async () => {}, subscribe: () => ({ close() {} }), media: { RTC: PC, getUserMedia: async () => { throw new Error("NotAllowedError") } } })
  assert.equal(await placeCall(PEER, "voice"), null)
  assert.equal(getCall().error, NO_MIC); assert.equal(getCall().state.phase, "idle")
  stop2(); stop(); off()
  assert.ok(seen.includes("calling") && seen.includes("ended"))
})

test("a sign-in that can't decrypt can't call: no Call buttons", () => {
  const stop = startCallService(() => ({ session: { method: "npub", pubkey: ME }, account: {} }), ["wss://inbox"], { subscribe: () => ({ close() {} }) })
  assert.equal(canCall(), false)
  stop()
  assert.match(src("src/components/calls/CallButtons.jsx"), /!canCall\(\) \|\| blocked/)
})

test("wired in: Call buttons in a conversation, the overlay in the app shell (not for read-only), the ring notification, Settings › Calls", () => {
  assert.match(src("src/screens/ConversationScreen.jsx"), /<CallButtons peer=\{peer\} me=\{me\} blocked=\{isBlocked\} \/>/)
  assert.match(src("main.jsx"), /\{!signer\?\.readOnly && <CallOverlay ctx=\{ctx\} \/>\}/)
  assert.match(src("src/components/useDmNotify.js"), /useCallNotice\(\)/)
  assert.equal(PAGES.calls?.title, "Calls")
  assert.match(src("src/screens/SettingsScreen.jsx"), /page === "calls" && <CallsPage \/>/)
  const page = src("src/screens/settings/CallsPage.jsx")
  assert.match(page, /Ring for/); assert.match(page, /Ignore call signals older than/)
})

test("no TURN anywhere in the calls code", () => {
  const dirs = ["src/net/calls", "src/components/calls"]
  for (const d of dirs) for (const f of readdirSync(new URL(`../${d}`, import.meta.url))) {
    const s = src(`${d}/${f}`).split("\n").filter(l => !/^\s*(\/\/|\*|\/\*)/.test(l)).join("\n")
    assert.doesNotMatch(s, /turns?:/i, `${d}/${f}`)
  }
})
