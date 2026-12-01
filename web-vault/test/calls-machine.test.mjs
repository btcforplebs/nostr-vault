// Calls W1: the call state machine against NIP-AC's state table (nips#2301 S1-S29, R1-R7, B1-B12) and Logen's rules
// (2026-12-01): callee follows the caller, ring + stale from settings, no candidate before Accept, never a host/LAN
// candidate, a failed connect ends with a reason, release runs once from every state.
import test from "node:test"
import assert from "node:assert/strict"
import { createCallMachine, ENDED_MS, CONNECT_MS, NO_DIRECT_PATH, REASON } from "../src/net/calls/call-machine.js"
import { outgoingCandidate, outgoingSdp, isPrivateAddress } from "../src/net/calls/call-privacy.js"
import { parseCandidate } from "../src/net/calls/nipac.js"

const ME = "a".repeat(64), PEER = "b".repeat(64), OTHER = "c".repeat(64), LOW = "1".repeat(64)
const CALL = "11111111-2222-4333-8444-555555555555", CALL2 = "21111111-2222-4333-8444-555555555555"
const SRFLX = { candidate: "candidate:1 1 udp 1686052607 203.0.113.7 54400 typ srflx raddr 192.168.1.20 rport 54400 generation 0", sdpMid: "0", sdpMLineIndex: 0 }
const HOST = { candidate: "candidate:2 1 udp 2122260223 192.168.1.20 54400 typ host generation 0", sdpMid: "0", sdpMLineIndex: 0 }
const MDNS = { candidate: "candidate:3 1 udp 2122260223 4f1c2a5e-1b2c-4d5e-8f90-123456789abc.local 54400 typ host", sdpMid: "0", sdpMLineIndex: 0 }
const RELAY = { candidate: "candidate:4 1 udp 41885439 198.51.100.4 3478 typ relay raddr 203.0.113.7 rport 54400", sdpMid: "0", sdpMLineIndex: 0 }
const SDP = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 192.168.1.20\r\na=rtcp:9 IN IP4 192.168.1.20\r\na=candidate:2 1 udp 2122260223 192.168.1.20 54400 typ host\r\na=end-of-candidates\r\n"

function rig({ follows = [PEER], blocked = [], ring = 60, stale = 20 } = {}) {
  let t = 1_800_000_000_000
  const pending = new Map(); let seq = 0
  const timers = { set: (f, ms) => { const id = ++seq; pending.set(id, { f, at: t + ms }); return id }, clear: id => pending.delete(id) }
  const advance = ms => { t += ms; for (const [id, x] of [...pending].sort((a, b) => a[1].at - b[1].at)) if (x.at <= t && pending.has(id)) { pending.delete(id); x.f() } }
  const sent = [], log = { release: 0, ice: [], answers: [], offers: [], reneg: [], changes: [] }
  const m = createCallMachine({
    me: ME,
    send: async (type, o) => { sent.push({ type, ...o }) },
    isFollowed: pk => follows.includes(pk), isBlocked: pk => blocked.includes(pk),
    settings: () => ({ ringSeconds: ring, staleSeconds: stale }),
    clock: () => t, timers,
    hooks: {
      onRelease: () => log.release++, onIce: c => log.ice.push(c), onAnswer: (s, o) => log.answers.push({ s, ...o }),
      onRemoteOffer: s => log.offers.push(s), onRenegotiate: s => log.reneg.push(s), onChange: s => log.changes.push(s.phase),
    },
  })
  let n = 0
  const sig = (type, o = {}) => ({ id: `${type}-${++n}-${Math.random()}`, from: PEER, type, callId: CALL, callType: type === "offer" ? "voice" : null, to: [ME], content: type === "offer" ? SDP : "", created_at: Math.floor(t / 1000), ...o })
  const flush = () => new Promise(r => setTimeout(r, 0))
  return { m, sent, log, sig, advance, flush, now: () => t }
}
const ring = r => { assert.equal(r.m.receive(r.sig("offer")), "ringing"); return r }
async function connectedCallee(r) { ring(r); r.m.accept("v=0 answer"); r.m.connected(); await r.flush(); return r }
async function calling(r) { r.m.call(PEER, "voice", SDP, { callId: CALL }); await r.flush(); return r }

test("S1/S22: an offer from someone you follow rings; S2: anyone else is dropped and nothing is sent", async () => {
  const r = rig(); ring(r)
  assert.equal(r.m.state.phase, "ringing"); assert.equal(r.m.state.peer, PEER); assert.equal(r.log.offers[0], SDP)
  const s = rig({ follows: [] })
  assert.equal(s.m.receive(s.sig("offer")), "not_followed"); assert.equal(s.m.state.phase, "idle")
  await s.flush(); assert.equal(s.sent.length, 0)
})

test("a blocked follow, an offer to someone else and a group offer never ring", async () => {
  const r = rig({ blocked: [PEER] }); assert.equal(r.m.receive(r.sig("offer")), "blocked")
  const s = rig(); assert.equal(s.m.receive(s.sig("offer", { to: [OTHER] })), "not_for_me")
  assert.equal(s.m.receive(s.sig("offer", { to: [ME, OTHER] })), "group")
  await s.flush(); assert.equal(s.sent.length + r.sent.length, 0)
})

test("S3/S4/S28: accept goes to connecting, ICE connected to connected, the call type carried through", async () => {
  const r = rig(); r.m.receive(r.sig("offer", { callType: "video" }))
  assert.ok(r.m.accept("v=0 answer")); assert.equal(r.m.state.phase, "connecting"); assert.equal(r.m.state.callType, "video")
  r.m.connected(); assert.equal(r.m.state.phase, "connected"); assert.equal(r.m.state.callType, "video")
  await r.flush()
  // I2 + multi-device: the answer goes to the caller with a copy to the user's other devices.
  assert.deepEqual(r.sent.map(x => [x.type, x.to, !!x.self]), [["answer", PEER, true]])
})

test("S5/S6: the peer hangs up, the call ends, then goes idle after ~2 s", async () => {
  const r = rig(); await connectedCallee(r)
  assert.equal(r.m.receive(r.sig("hangup")), "ended"); assert.equal(r.m.state.reason, "peer_hangup")
  r.advance(ENDED_MS - 1); assert.equal(r.m.state.phase, "ended")
  r.advance(1); assert.equal(r.m.state.phase, "idle")
})

test("S7/S8: calling sends one offer; the answer moves it to connecting", async () => {
  const r = rig(); await calling(r)
  assert.equal(r.m.state.phase, "calling")
  assert.deepEqual(r.sent.map(x => [x.type, x.to, x.callType]), [["offer", PEER, "voice"]])
  assert.equal(r.m.receive(r.sig("answer", { content: "v=0 a" })), "connecting")
  assert.equal(r.log.answers[0].s, "v=0 a"); assert.equal(r.log.answers[0].renegotiation, false)
})

test("S9/S10: decline ends REJECTED and tells the caller + own devices; a peer's reject ends PEER_REJECTED", async () => {
  const r = rig(); ring(r); r.m.decline(); await r.flush()
  assert.equal(r.m.state.reason, "declined"); assert.deepEqual(r.sent.map(x => [x.type, !!x.self]), [["reject", true]])
  const s = rig(); await calling(s)
  s.m.receive(s.sig("reject")); assert.equal(s.m.state.reason, "peer_rejected")
  const b = rig(); await calling(b)
  b.m.receive(b.sig("reject", { content: "busy" })); assert.equal(b.m.state.reason, "busy"); assert.equal(b.m.state.detail, REASON.busy)
})

test("S11/I7: a follow calling during a call gets busy and the call goes on; a stranger gets nothing", async () => {
  const r = rig({ follows: [PEER, OTHER] }); await connectedCallee(r)
  assert.equal(r.m.receive(r.sig("offer", { from: OTHER, callId: CALL2 })), "busy"); await r.flush()
  assert.equal(r.m.state.phase, "connected")
  assert.deepEqual(r.sent.at(-1), { type: "reject", to: OTHER, callId: CALL2, content: "busy" })
  const before = r.sent.length
  assert.equal(r.m.receive(r.sig("offer", { from: LOW, callId: CALL2 })), "not_followed"); await r.flush()
  assert.equal(r.sent.length, before)
})

test("S12: a signal older than the stale setting (or that far ahead) changes nothing; the setting is read each time", async () => {
  const r = rig({ stale: 20 })
  assert.equal(r.m.receive(r.sig("offer", { created_at: Math.floor(r.now() / 1000) - 21 })), "stale")
  assert.equal(r.m.receive(r.sig("offer", { created_at: Math.floor(r.now() / 1000) + 21 })), "stale")
  assert.equal(r.m.state.phase, "idle")
  const s = rig({ stale: 45 })
  assert.equal(s.m.receive(s.sig("offer", { created_at: Math.floor(s.now() / 1000) - 30 })), "ringing")
})

test("S13: the same event twice (two relays) counts once", () => {
  const r = rig(); const offer = r.sig("offer")
  assert.equal(r.m.receive(offer), "ringing"); r.m.decline()
  assert.equal(r.m.receive(offer), "duplicate")
})

test("S14/S15/S17: our own ICE, hangup, answer echoes are ignored outside ringing", async () => {
  const r = rig(); await connectedCallee(r)
  assert.equal(r.m.receive(r.sig("ice", { from: ME, content: JSON.stringify(SRFLX) })), "self")
  assert.equal(r.m.receive(r.sig("hangup", { from: ME, to: [PEER] })), "self"); assert.equal(r.m.state.phase, "connected")
  const s = rig(); await calling(s)
  assert.equal(s.m.receive(s.sig("answer", { from: ME, to: [ME] })), "self"); assert.equal(s.m.state.phase, "calling")
})

test("S16: our own answer (or reject) for the ringing call ends it as handled elsewhere; another call-id doesn't", () => {
  const r = rig(); ring(r)
  assert.equal(r.m.receive(r.sig("answer", { from: ME, to: [ME], callId: CALL2 })), "self"); assert.equal(r.m.state.phase, "ringing")
  assert.equal(r.m.receive(r.sig("answer", { from: ME, to: [ME] })), "answered_elsewhere")
  const s = rig(); ring(s)
  assert.equal(s.m.receive(s.sig("reject", { from: ME, to: [ME] })), "rejected_elsewhere")
})

test("S18-S21: hangup from calling, connecting and connected ends HANGUP; from idle it's a no-op", async () => {
  for (const setup of [calling, async r => { await calling(r); r.m.receive(r.sig("answer")) }, connectedCallee]) {
    const r = rig(); await setup(r)
    assert.ok(r.m.hangup()); assert.equal(r.m.state.reason, "hangup"); await r.flush()
    assert.equal(r.sent.at(-1).type, "hangup")
  }
  const r = rig(); assert.equal(r.m.hangup(), false); assert.equal(r.m.state.phase, "idle")
})

test("S23/S24: an answer or hangup with the wrong call-id, or from someone else, is ignored", async () => {
  const r = rig({ follows: [PEER, OTHER] }); await calling(r)
  assert.equal(r.m.receive(r.sig("answer", { callId: CALL2 })), "ignored"); assert.equal(r.m.state.phase, "calling")
  assert.equal(r.m.receive(r.sig("answer", { from: OTHER })), "ignored")
  const s = rig(); await connectedCallee(s)
  assert.equal(s.m.receive(s.sig("hangup", { callId: CALL2 })), "ignored"); assert.equal(s.m.state.phase, "connected")
})

test("S25: ICE in connecting reaches the media code; S27: reset goes idle; S29: caller cancels while ringing", async () => {
  const r = rig(); ring(r); r.m.accept("v=0 a")
  assert.equal(r.m.receive(r.sig("ice", { content: JSON.stringify(SRFLX) })), "ice"); assert.deepEqual(r.log.ice, [SRFLX])
  r.m.reset(); assert.equal(r.m.state.phase, "idle")
  const s = rig(); ring(s); assert.equal(s.m.receive(s.sig("hangup")), "ended"); assert.equal(s.m.state.reason, "cancelled")
})

test("R1-R7: renegotiation in connecting/connected is forwarded, answered with a 25051; glare: higher pubkey wins", async () => {
  const r = rig(); assert.equal(r.m.receive(r.sig("renegotiate")), "ignored") // R3 idle
  await connectedCallee(r)
  assert.equal(r.m.receive(r.sig("renegotiate", { content: "v=0 new", callId: CALL2 })), "ignored") // R4
  assert.equal(r.m.receive(r.sig("renegotiate", { content: "v=0 new" })), "renegotiate"); assert.deepEqual(r.log.reneg, ["v=0 new"])
  r.m.answerRenegotiation("v=0 ans"); await r.flush()
  assert.equal(r.sent.at(-1).type, "answer"); assert.equal(r.sent.at(-1).callId, CALL) // R5/R7
  r.m.renegotiate("v=0 mine"); await r.flush(); assert.equal(r.sent.at(-1).type, "renegotiate")
  r.m.receive(r.sig("answer", { content: "v=0 theirs" })); assert.equal(r.log.answers.at(-1).renegotiation, true)
  assert.equal(r.m.winsGlare(), false) // "a…" < "b…"
})

test("ring timeout from the setting: an unanswered call ends no_answer and hangs up; an ignored ring ends missed", async () => {
  const r = rig({ ring: 30 }); await calling(r)
  r.advance(29_999); assert.equal(r.m.state.phase, "calling")
  r.advance(1); assert.equal(r.m.state.reason, "no_answer"); await r.flush(); assert.equal(r.sent.at(-1).type, "hangup")
  const s = rig({ ring: 60 }); ring(s); s.advance(60_000); assert.equal(s.m.state.reason, "missed")
  await s.flush(); assert.equal(s.sent.length, 0, "a missed call sends nothing")
})

test("a connect that doesn't happen ends with a reason, and the peer is told", async () => {
  const r = rig(); ring(r); r.m.accept("v=0 a"); await r.flush()
  r.advance(CONNECT_MS); await r.flush()
  assert.equal(r.m.state.phase, "ended"); assert.equal(r.m.state.reason, "failed"); assert.equal(r.m.state.detail, NO_DIRECT_PATH)
  assert.deepEqual([r.sent.at(-1).type, r.sent.at(-1).content], ["hangup", "error"])
  const s = rig(); await connectedCallee(s); s.m.fail("Connection lost.")
  assert.equal(s.m.state.detail, "Connection lost.")
})

test("release runs exactly once per call, from every state that ends", async () => {
  const cases = {
    calling: r => calling(r), ringing: r => ring(r),
    connecting: async r => { ring(r); r.m.accept("a") }, connected: connectedCallee,
  }
  for (const [name, setup] of Object.entries(cases)) {
    for (const finish of ["hangup", "fail", "reset", "peer"]) {
      const r = rig(); await setup(r)
      if (finish === "peer") r.m.receive(r.sig(name === "calling" ? "reject" : "hangup"))
      else r.m[finish]()
      r.m.hangup(); r.m.reset(); r.advance(ENDED_MS * 2)
      assert.equal(r.log.release, 1, `${name} → ${finish}`)
      assert.equal(r.m.state.phase, "idle")
      assert.deepEqual(r.m.debug().heldLocal, 0)
    }
  }
})

test("no candidate leaves before Accept: held while ringing/calling, sent once both sides are connecting", async () => {
  const r = rig(); ring(r)
  assert.equal(r.m.sendIce(SRFLX), "held"); await r.flush()
  assert.equal(r.sent.length, 0)
  r.m.accept("v=0 a"); await r.flush()
  assert.deepEqual(r.sent.map(x => x.type), ["answer", "ice"])
  // Caller: its candidates wait for the answer.
  const s = rig(); await calling(s)
  assert.equal(s.m.sendIce(SRFLX), "held"); await s.flush(); assert.deepEqual(s.sent.map(x => x.type), ["offer"])
  s.m.receive(s.sig("answer")); await s.flush(); assert.deepEqual(s.sent.map(x => x.type), ["offer", "ice"])
  assert.equal(s.m.sendIce(SRFLX), "sent")
  // A call declined while candidates were held sends none of them.
  const d = rig(); ring(d); d.m.sendIce(SRFLX); d.m.decline(); await d.flush()
  assert.deepEqual(d.sent.map(x => x.type), ["reject"])
})

test("no host, mDNS, relay or LAN candidate ever leaves; a srflx one leaves with its raddr zeroed", async () => {
  const r = rig(); ring(r); r.m.accept("v=0 a")
  for (const c of [HOST, MDNS, RELAY, { candidate: "" }, { ...SRFLX, candidate: SRFLX.candidate.replace("203.0.113.7", "10.0.0.5") }, { ...SRFLX, candidate: SRFLX.candidate.replace("203.0.113.7", "100.100.1.1") }])
    assert.equal(r.m.sendIce(c), "dropped", c.candidate)
  assert.equal(r.m.sendIce(SRFLX), "sent"); await r.flush()
  const out = r.sent.filter(x => x.type === "ice").map(x => parseCandidate(x.content).candidate)
  assert.equal(out.length, 1)
  assert.match(out[0], /203\.0\.113\.7 54400 typ srflx raddr 0\.0\.0\.0 rport 0/)
  assert.ok(!out[0].includes("192.168"))
})

test("every SDP that leaves has no candidates and no address", async () => {
  const r = rig(); r.m.call(PEER, "video", SDP, { callId: CALL }); await r.flush()
  const sdp = r.sent[0].content
  assert.ok(!/a=candidate|end-of-candidates|192\.168/.test(sdp), sdp)
  assert.match(sdp, /c=IN IP4 0\.0\.0\.0/); assert.match(sdp, /a=rtcp:9 IN IP4 0\.0\.0\.0/)
  const s = rig(); ring(s); s.m.accept(SDP); await s.flush(); assert.ok(!/192\.168|a=candidate/.test(s.sent[0].content))
  assert.equal(outgoingSdp("v=0\r\nc=IN IP6 fe80::1\r\n"), "v=0\r\nc=IN IP4 0.0.0.0\r\n")
})

test("private addresses are recognised", () => {
  for (const a of ["10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.1", "127.0.0.1", "169.254.1.1", "100.64.0.1", "0.0.0.0", "fe80::1", "fd00::5", "::1", "x.local", "::ffff:192.168.1.1"])
    assert.ok(isPrivateAddress(a), a)
  for (const a of ["203.0.113.7", "8.8.8.8", "172.32.0.1", "2001:db8::1", "100.128.0.1"]) assert.ok(!isPrivateAddress(a), a)
  assert.equal(outgoingCandidate({ candidate: "garbage" }), null)
})

test("B1-B3/B8-B10: remote candidates before a call are buffered per sender and drained into the accepted call only", async () => {
  const r = rig({ follows: [PEER, OTHER] })
  r.m.receive(r.sig("ice", { content: JSON.stringify(SRFLX) }))
  r.m.receive(r.sig("ice", { content: JSON.stringify({ ...SRFLX, sdpMLineIndex: 1 }) }))
  r.m.receive(r.sig("ice", { from: OTHER, content: JSON.stringify(SRFLX) }))
  r.m.receive(r.sig("ice", { callId: CALL2, content: JSON.stringify(SRFLX) })) // another call from the same sender
  assert.equal(r.m.debug().buffered, 4)
  ring(r); assert.equal(r.log.ice.length, 0, "not while ringing")
  r.m.accept("v=0 a")
  assert.deepEqual(r.log.ice.map(c => c.sdpMLineIndex), [0, 1])
  assert.equal(r.m.debug().buffered, 1, "OTHER's buffer is untouched (B9/B10)")
})

test("caller: candidates that arrive before the answer are buffered and drained when it comes", async () => {
  const r = rig(); await calling(r)
  assert.equal(r.m.receive(r.sig("ice", { content: JSON.stringify(SRFLX) })), "buffered")
  r.m.receive(r.sig("answer")); assert.deepEqual(r.log.ice, [SRFLX])
})

test("a late copy of an ended call's offer never rings again", async () => {
  const r = rig(); ring(r); r.m.decline(); r.advance(ENDED_MS)
  assert.equal(r.m.receive(r.sig("offer")), "over")
})

test("you can't call yourself, or call while a call is on", async () => {
  const r = rig()
  assert.equal(r.m.call(ME, "voice", SDP), null)
  assert.ok(r.m.call(PEER, "voice", SDP))
  assert.equal(r.m.call(OTHER, "voice", SDP), null)
})

test("an offer that couldn't be sent ends the call with a reason", async () => {
  const m = createCallMachine({ me: ME, send: async () => { throw new Error("no relays") } })
  m.call(PEER, "voice", SDP); await new Promise(r => setTimeout(r, 0))
  assert.equal(m.state.phase, "ended"); assert.equal(m.state.reason, "failed"); assert.match(m.state.detail, /relays/)
  m.reset()
})

test("the peer giving up on connecting ends this side with the reason too", async () => {
  const r = rig(); await calling(r); r.m.receive(r.sig("answer"))
  r.m.receive(r.sig("hangup", { content: "error" }))
  assert.equal(r.m.state.reason, "failed"); assert.equal(r.m.state.detail, NO_DIRECT_PATH)
  const s = rig(); await connectedCallee(s); s.m.receive(s.sig("hangup", { content: "error" }))
  assert.equal(s.m.state.reason, "peer_hangup")
})
