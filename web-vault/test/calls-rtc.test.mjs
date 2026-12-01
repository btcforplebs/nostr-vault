// Calls W2: the media side against a fake RTCPeerConnection that gathers host, mDNS, srflx and relay candidates the
// moment a local description is set, as a browser does. Logen 2026-12-01: STUN only (no TURN entry at all), no
// candidate before Accept, never a host/LAN candidate, a failed connect ends with a reason, release stops everything.
import test from "node:test"
import assert from "node:assert/strict"
import { createCallMachine, ENDED_MS, NO_DIRECT_PATH } from "../src/net/calls/call-machine.js"
import { createCallMedia, rtcConfig, STUN_SERVERS, LOST_MS, CONNECTION_LOST, NO_MIC } from "../src/net/calls/rtc.js"
import { parseCandidate } from "../src/net/calls/nipac.js"

const ME = "a".repeat(64), PEER = "b".repeat(64)
const CANDS = [
  "candidate:1 1 udp 2122260223 192.168.1.20 54400 typ host generation 0",
  "candidate:2 1 udp 2122260223 4f1c2a5e-1b2c-4d5e-8f90-123456789abc.local 54401 typ host",
  "candidate:3 1 udp 1686052607 203.0.113.7 54400 typ srflx raddr 192.168.1.20 rport 54400 generation 0",
  "candidate:4 1 udp 41885439 198.51.100.4 3478 typ relay raddr 203.0.113.7 rport 54400",
  "candidate:5 1 tcp 1518280447 10.0.0.9 9 typ host tcptype active",
]
const SDP_WITH_HOST = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\nm=audio 54400 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 192.168.1.20\r\na=candidate:1 1 udp 2122260223 192.168.1.20 54400 typ host\r\n"

class FakeTrack { constructor(kind) { this.kind = kind; this.enabled = true; this.readyState = "live" } stop() { this.readyState = "ended" } }
class FakeStream {
  constructor(tracks = []) { this.tracks = [...tracks] }
  getTracks() { return [...this.tracks] } getAudioTracks() { return this.tracks.filter(t => t.kind === "audio") } getVideoTracks() { return this.tracks.filter(t => t.kind === "video") }
  addTrack(t) { this.tracks.push(t) } removeTrack(t) { this.tracks = this.tracks.filter(x => x !== t) }
}
const made = []
class FakePC {
  constructor(cfg) { this.cfg = cfg; this.senders = []; this.closed = false; this.signalingState = "stable"; this.remoteDescription = null; this.added = []; this.log = []; made.push(this) }
  addTrack(t) { const s = { track: t }; this.senders.push(s); return s }
  removeTrack(s) { this.senders = this.senders.filter(x => x !== s) }
  getSenders() { return this.senders }
  async createOffer() { return { type: "offer", sdp: SDP_WITH_HOST } }
  async createAnswer() { return { type: "answer", sdp: SDP_WITH_HOST } }
  async setLocalDescription(d) {
    this.log.push(`local:${d.type}`)
    if (d.type === "rollback") { this.signalingState = "stable"; return }
    this.signalingState = d.type === "offer" ? "have-local-offer" : "stable"
    if (!this.gathered) { this.gathered = true; queueMicrotask(() => { for (const c of CANDS) this.onicecandidate?.({ candidate: { candidate: c, sdpMid: "0", sdpMLineIndex: 0 } }); this.onicecandidate?.({ candidate: null }) }) }
  }
  async setRemoteDescription(d) { this.log.push(`remote:${d.type}`); this.remoteDescription = d; this.signalingState = d.type === "offer" ? "have-remote-offer" : "stable" }
  async addIceCandidate(c) { this.added.push(c) }
  close() { this.closed = true }
  set(state) { this.connectionState = state; this.onconnectionstatechange?.() }
}

function rig({ deny = false, RTC = FakePC } = {}) {
  const sent = [], streams = []
  let t = 0; const pending = new Map(); let seq = 0
  const timers = { set: (f, ms) => { const id = ++seq; pending.set(id, { f, at: t + ms }); return id }, clear: id => pending.delete(id) }
  const advance = ms => { t += ms; for (const [id, x] of [...pending]) if (x.at <= t && pending.has(id)) { pending.delete(id); x.f() } }
  const opened = []
  const media = createCallMedia({
    RTC, MediaStreamCtor: FakeStream, timers, onStreams: s => streams.push(s),
    getUserMedia: async c => { if (deny) throw new Error("Permission denied"); const s = new FakeStream([new FakeTrack("audio"), ...(c.video ? [new FakeTrack("video")] : [])]); opened.push(s); return s },
  })
  const m = createCallMachine({ me: ME, send: async (type, o) => { sent.push({ type, ...o }) }, isFollowed: () => true, clock: () => 1_800_000_000_000 + t, timers, hooks: media.hooks() })
  media.attach(m)
  const flush = async () => { for (let i = 0; i < 10; i++) await new Promise(r => setTimeout(r, 0)) }
  let n = 0
  const sig = (type, o = {}) => ({ id: `${type}-${++n}`, from: PEER, type, callId: m.state.callId, callType: null, to: [ME], content: "", created_at: Math.floor((1_800_000_000_000 + t) / 1000), ...o })
  return { m, media, sent, streams, flush, sig, advance, opened }
}
const iceOut = sent => sent.filter(x => x.type === "ice").map(x => parseCandidate(x.content).candidate)
const ringing = async r => {
  r.m.receive({ id: "offer-x", from: PEER, type: "offer", callId: "11111111-2222-4333-8444-555555555555", callType: "voice", to: [ME], content: "v=0 offer", created_at: Math.floor(1_800_000_000_000 / 1000) })
}

test("STUN only: the peer connection gets STUN servers and no TURN entry at all", () => {
  const cfg = rtcConfig()
  const urls = cfg.iceServers.flatMap(s => [].concat(s.urls))
  assert.ok(urls.length > 0 && urls.every(u => /^stun:/.test(u)), urls.join())
  assert.ok(cfg.iceServers.every(s => !("username" in s) && !("credential" in s)))
  assert.equal(cfg.iceTransportPolicy, "all")
  assert.deepEqual(cfg.iceServers, STUN_SERVERS)
})

test("caller: the offer goes out with no candidates or address; its candidates wait for the answer", async () => {
  const r = rig()
  await r.media.call(PEER, "voice"); await r.flush()
  assert.deepEqual(r.sent.map(x => x.type), ["offer"], "nothing but the offer before the answer")
  assert.ok(!/a=candidate|192\.168/.test(r.sent[0].content))
  assert.equal(made.at(-1).cfg.iceServers, STUN_SERVERS)
  r.m.receive(r.sig("answer", { content: "v=0 answer" })); await r.flush()
  assert.deepEqual(made.at(-1).log, ["local:offer", "remote:answer"])
  const out = iceOut(r.sent)
  assert.equal(out.length, 1, out.join("\n"))
  assert.match(out[0], /203\.0\.113\.7 54400 typ srflx raddr 0\.0\.0\.0 rport 0/)
})

test("callee: nothing is opened (mic, peer connection) or sent while ringing; after Accept only the srflx candidate leaves", async () => {
  const r = rig()
  const before = made.length
  await ringing(r); await r.flush()
  assert.equal(made.length, before, "no peer connection while ringing"); assert.equal(r.opened.length, 0, "no microphone while ringing")
  // A candidate from the caller while ringing is kept (B8) and added after Accept, once the remote description is set.
  r.m.receive(r.sig("ice", { content: JSON.stringify({ candidate: "candidate:9 1 udp 1 198.51.100.9 6000 typ srflx", sdpMid: "0", sdpMLineIndex: 0 }) }))
  assert.equal(r.sent.length, 0)
  assert.ok(await r.media.accept()); await r.flush()
  const pc = made.at(-1)
  assert.deepEqual(pc.log, ["remote:offer", "local:answer"])
  assert.equal(pc.added.length, 1, "the ringing-time candidate reached the peer connection")
  assert.deepEqual(r.sent.map(x => x.type), ["answer", "ice"])
  assert.ok(!/a=candidate|192\.168/.test(r.sent[0].content))
  assert.ok(iceOut(r.sent).every(c => / typ srflx /.test(c) && !/192\.168|\.local|10\.0\.0/.test(c)))
})

test("declining never opens the microphone and drops everything", async () => {
  const r = rig(); const before = made.length
  await ringing(r); r.media.decline(); await r.flush()
  assert.equal(made.length, before); assert.equal(r.opened.length, 0); assert.deepEqual(r.sent.map(x => x.type), ["reject"])
})

test("a remote candidate that comes before the answer waits for the remote description (per-session buffer)", async () => {
  const r = rig()
  await r.media.call(PEER, "voice"); await r.flush()
  const pc = made.at(-1)
  r.media.hooks().onIce({ candidate: "candidate:9 1 udp 1 198.51.100.9 6000 typ srflx", sdpMid: "0", sdpMLineIndex: 0 })
  assert.equal(pc.added.length, 0)
  r.m.receive(r.sig("answer", { content: "v=0 a" })); await r.flush()
  assert.equal(pc.added.length, 1)
})

test("ICE connected moves the call to connected; ICE failed before that ends it with the no-direct-path reason", async () => {
  const r = rig()
  await r.media.call(PEER, "voice"); r.m.receive(r.sig("answer")); await r.flush()
  made.at(-1).set("connected"); assert.equal(r.m.state.phase, "connected")
  const f = rig()
  await f.media.call(PEER, "voice"); f.m.receive(f.sig("answer")); await f.flush()
  made.at(-1).set("failed")
  assert.equal(f.m.state.phase, "ended"); assert.equal(f.m.state.detail, NO_DIRECT_PATH)
  await f.flush(); assert.deepEqual([f.sent.at(-1).type, f.sent.at(-1).content], ["hangup", "error"])
})

test("a connected call whose link stays down ends with Connection lost; one that recovers goes on", async () => {
  const r = rig()
  await r.media.call(PEER, "voice"); r.m.receive(r.sig("answer")); await r.flush()
  const pc = made.at(-1); pc.set("connected"); pc.set("disconnected")
  r.advance(LOST_MS - 1); pc.set("connected"); r.advance(LOST_MS); assert.equal(r.m.state.phase, "connected")
  pc.set("disconnected"); r.advance(LOST_MS)
  assert.equal(r.m.state.phase, "ended"); assert.equal(r.m.state.detail, CONNECTION_LOST)
})

test("release on hangup from every state: tracks stopped, peer connection closed, nothing live", async () => {
  const setups = {
    calling: async r => { await r.media.call(PEER, "video") },
    connecting: async r => { await ringing(r); await r.media.accept() },
    connected: async r => { await r.media.call(PEER, "video"); r.m.receive(r.sig("answer")); await r.flush(); made.at(-1).set("connected") },
  }
  for (const [name, setup] of Object.entries(setups)) {
    for (const end of ["hangup", "peer"]) {
      const r = rig(); await setup(r); await r.flush()
      const pc = made.at(-1), tracks = r.opened.flatMap(s => s.getTracks())
      assert.ok(tracks.length > 0)
      if (end === "hangup") r.media.hangup(); else r.m.receive(r.sig(name === "calling" ? "reject" : "hangup"))
      assert.equal(r.m.state.phase, "ended", `${name}/${end}`)
      assert.ok(tracks.every(t => t.readyState === "ended"), `${name}/${end}: every camera/mic track stopped`)
      assert.ok(pc.closed, `${name}/${end}: peer connection closed`)
      assert.equal(r.media.pc, null); assert.equal(r.media.local, null)
      assert.deepEqual(r.streams.at(-1), { local: null, remote: null })
      // A candidate gathered after the end goes nowhere.
      await r.flush()
      const sentBefore = r.sent.length
      pc.onicecandidate?.({ candidate: { candidate: CANDS[2], sdpMid: "0", sdpMLineIndex: 0 } }); await r.flush()
      assert.equal(r.sent.length, sentBefore)
      r.advance(ENDED_MS)
    }
  }
})

test("a call placed while the microphone is refused fails with our sentence and opens nothing", async () => {
  const r = rig({ deny: true }); const before = made.length
  await assert.rejects(r.media.call(PEER, "voice"), e => e.message === NO_MIC)
  assert.equal(made.length, before); assert.equal(r.sent.length, 0); assert.equal(r.m.state.phase, "idle")
  const s = rig({ deny: true }); await ringing(s)
  await assert.rejects(s.media.accept())
  assert.equal(s.m.state.phase, "ended"); assert.equal(s.m.state.detail, NO_MIC)
})

test("hanging up while the answer is being made leaves nothing open", async () => {
  const r = rig(); await ringing(r)
  const p = r.media.accept()
  r.media.hangup()
  assert.equal(await p, false); await r.flush()
  assert.ok(r.opened.flatMap(s => s.getTracks()).every(t => t.readyState === "ended"))
  assert.ok(!r.sent.some(x => x.type === "answer" || x.type === "ice"), "no answer or candidate after the hangup")
})

test("renegotiation: video on sends a 25055; their offer is answered with a 25051; glare: the lower pubkey rolls back", async () => {
  const r = rig()
  await r.media.call(PEER, "voice"); r.m.receive(r.sig("answer")); await r.flush(); made.at(-1).set("connected")
  await r.media.setVideo(true); await r.flush()
  assert.equal(r.sent.at(-1).type, "renegotiate"); assert.ok(!/a=candidate|192\.168/.test(r.sent.at(-1).content))
  const pc = made.at(-1)
  assert.equal(pc.signalingState, "have-local-offer")
  // Glare: ME ("a…") is lower than PEER ("b…"), so ours is rolled back and theirs answered.
  r.m.receive(r.sig("renegotiate", { content: "v=0 theirs" })); await r.flush()
  assert.ok(pc.log.includes("local:rollback")); assert.equal(r.sent.at(-1).type, "answer")
  await r.media.setVideo(false); await r.flush()
  assert.ok(!pc.getSenders().some(s => s.track?.kind === "video"))
  assert.equal(r.media.setMuted(true), true); assert.ok(r.media.local.getAudioTracks().every(t => !t.enabled))
})

test("ICE that connected a moment before the machine reached connecting still counts", async () => {
  // ICE reports connected (its one event) while the callee is still ringing, before machine.accept().
  class EarlyPC extends FakePC { async setLocalDescription(d) { await super.setLocalDescription(d); this.connectionState = "connected"; this.onconnectionstatechange?.() } }
  const r = rig({ RTC: EarlyPC }); await ringing(r)
  await r.media.accept()
  assert.equal(r.m.state.phase, "connected")
})
