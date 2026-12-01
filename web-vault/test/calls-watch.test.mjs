// Calls W1: the full signaling pipeline (nips#2301 I1-I10): two sessions with throwaway keys, their wraps carried by
// a fake relay (nothing is published anywhere), each opened by the receiver's own signer.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { startCalls, senderFor, deliver, OPEN_PER_MINUTE } from "../src/net/calls/call-watch.js"
import { WRAP_KIND, signSignal, signalTemplate, wrapSignal, newCallId } from "../src/net/calls/nipac.js"

const pk = sk => getPublicKey(sk)
const cryptoOf = sk => ({
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
})
const SDP = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"
const flush = async (n = 30) => { for (let i = 0; i < n; i++) await new Promise(r => setTimeout(r, 1)) }

// One fake relay for everyone: publish stores and pushes to subscriptions whose #p matches.
function bus() {
  const subs = new Set(), events = []
  return {
    events,
    publish: (urls, ev) => { events.push({ urls, ev }); for (const s of subs) if (s.filter.kinds.includes(ev.kind) && ev.tags.some(t => t[0] === "p" && s.filter["#p"].includes(t[1]))) queueMicrotask(() => s.onevent(ev)); return [Promise.resolve("")] },
    subscribe: (ctx, relays, filter, { onevent }) => { const s = { filter, onevent, relays }; subs.add(s); return { close: () => subs.delete(s) } },
    subs,
  }
}

function session(sk, net, { follows = [] } = {}) {
  const ctx = { session: { method: "nip07", pubkey: pk(sk) }, signer: { signEvent: async t => finalizeEvent(t, sk) }, account: { follows, relays: { read: ["wss://r"], write: ["wss://w"] } } }
  const log = { release: 0, offers: [], answers: [], ice: [], phases: [] }
  const send = senderFor(ctx, { publish: net.publish, relaysOf: async () => ["wss://inbox"], wait: 100 })
  const { machine, stop } = startCalls(() => ctx, ["wss://inbox"], {
    crypto: cryptoOf(sk), send, subscribe: net.subscribe,
    hooks: { onRelease: () => log.release++, onRemoteOffer: s => log.offers.push(s), onAnswer: s => log.answers.push(s), onIce: c => log.ice.push(c), onChange: s => log.phases.push(s.phase) },
  })
  return { ctx, machine, stop, log }
}

test("the subscription asks for kind 21059 to the user, from the stale cut-off on", () => {
  const net = bus(), A = generateSecretKey()
  const s = session(A, net)
  const [sub] = [...net.subs]
  assert.deepEqual(sub.filter.kinds, [WRAP_KIND]); assert.deepEqual(sub.filter["#p"], [pk(A)])
  assert.ok(Math.abs(sub.filter.since - (Math.floor(Date.now() / 1000) - 20)) <= 1)
  s.stop(); assert.equal(net.subs.size, 0)
})

test("I1-I4, I10: offer → ring → accept → ICE → hangup between two sessions, every signal a 21059", async () => {
  const net = bus(), A = generateSecretKey(), B = generateSecretKey()
  const alice = session(A, net), bob = session(B, net, { follows: [pk(A)] })
  const callId = alice.machine.call(pk(B), "video", SDP)
  await flush()
  assert.equal(net.events.length, 1, "I1: one wrap"); assert.equal(net.events[0].ev.kind, WRAP_KIND)
  assert.notEqual(net.events[0].ev.pubkey, pk(A))
  assert.equal(bob.machine.state.phase, "ringing"); assert.equal(bob.machine.state.callType, "video"); assert.equal(bob.machine.state.callId, callId)
  assert.equal(bob.log.offers[0], SDP)

  bob.machine.sendIce({ candidate: "candidate:1 1 udp 1686052607 203.0.113.7 54400 typ srflx raddr 10.0.0.2 rport 1", sdpMid: "0", sdpMLineIndex: 0 })
  await flush()
  assert.equal(net.events.length, 1, "nothing leaves Bob before Accept")
  bob.machine.accept("v=0 answer")
  await flush()
  // I2: the answer to Alice and a copy to Bob's own devices; then Bob's held candidate.
  assert.equal(alice.machine.state.phase, "connecting"); assert.deepEqual(alice.log.answers, ["v=0 answer"])
  assert.equal(alice.log.ice.length, 1); assert.match(alice.log.ice[0].candidate, /raddr 0\.0\.0\.0 rport 0/)
  const toBob = net.events.filter(e => e.ev.tags[0][1] === pk(B)).length
  assert.equal(toBob, 2, "offer reached nobody else; Bob's self-copy of the answer is addressed to Bob")

  alice.machine.connected(); bob.machine.connected()
  alice.machine.hangup(); await flush()
  assert.equal(bob.machine.state.phase, "ended"); assert.equal(bob.machine.state.reason, "peer_hangup")
  assert.equal(alice.log.release, 1); assert.equal(bob.log.release, 1)
  alice.stop(); bob.stop()
})

test("I3: a declined call reaches the caller as a reject; a stranger's call never rings and gets nothing back", async () => {
  const net = bus(), A = generateSecretKey(), B = generateSecretKey(), C = generateSecretKey()
  const alice = session(A, net), bob = session(B, net, { follows: [pk(A)] }), carol = session(C, net)
  alice.machine.call(pk(B), "voice", SDP); await flush()
  bob.machine.decline(); await flush()
  assert.equal(alice.machine.state.reason, "peer_rejected")
  const before = net.events.length
  carol.machine.call(pk(B), "voice", SDP); await flush()
  assert.equal(bob.machine.state.phase, "ended", "still the ended call, not ringing for Carol")
  assert.equal(net.events.length, before + 1, "only Carol's offer; Bob sent nothing")
  for (const s of [alice, bob, carol]) s.stop()
})

test("multi-device: Bob's second session stops ringing when the first accepts", async () => {
  const net = bus(), A = generateSecretKey(), B = generateSecretKey()
  const alice = session(A, net), bob1 = session(B, net, { follows: [pk(A)] }), bob2 = session(B, net, { follows: [pk(A)] })
  alice.machine.call(pk(B), "voice", SDP); await flush()
  assert.equal(bob1.machine.state.phase, "ringing"); assert.equal(bob2.machine.state.phase, "ringing")
  bob1.machine.accept("v=0 a"); await flush()
  assert.equal(bob2.machine.state.reason, "answered_elsewhere"); assert.equal(bob1.machine.state.phase, "connecting")
  for (const s of [alice, bob1, bob2]) s.stop()
})

test("an old offer a relay replays doesn't ring", async () => {
  const net = bus(), A = generateSecretKey(), B = generateSecretKey()
  const bob = session(B, net, { follows: [pk(A)] })
  const old = await signSignal({ signEvent: async t => finalizeEvent(t, A) }, pk(A), signalTemplate("offer", { to: pk(B), callId: newCallId(), content: SDP, callType: "voice", created_at: Math.floor(Date.now() / 1000) - 60 }))
  net.publish(["wss://inbox"], wrapSignal(old, pk(B))); await flush()
  assert.equal(bob.machine.state.phase, "idle")
  bob.stop()
})

test("opening is capped per minute, so a flood of wraps can't keep the signer busy", async () => {
  const net = bus(), B = generateSecretKey()
  let asked = 0
  const ctx = { session: { method: "nip46", pubkey: pk(B) }, signer: {}, account: { follows: [] } }
  const c = cryptoOf(B)
  startCalls(() => ctx, ["wss://inbox"], { crypto: { decrypt: async (...a) => { asked++; return c.decrypt(...a) } }, send: async () => {}, subscribe: net.subscribe })
  const X = generateSecretKey()
  for (let i = 0; i < OPEN_PER_MINUTE.nip46 + 10; i++) {
    const s = await signSignal({ signEvent: async t => finalizeEvent(t, X) }, pk(X), signalTemplate("hangup", { to: pk(B), callId: newCallId() }))
    net.publish(["wss://inbox"], wrapSignal(s, pk(B)))
  }
  await flush()
  assert.equal(asked, OPEN_PER_MINUTE.nip46)
})

test("deliver sends to the peer's DM relays (3 at most) and fails when none takes it", async () => {
  const ctx = { session: { method: "nip07", pubkey: "a".repeat(64) }, signer: {} }
  const S = generateSecretKey(), PEER = pk(generateSecretKey())
  const signed = await signSignal({ signEvent: async t => finalizeEvent(t, S) }, pk(S), signalTemplate("hangup", { to: PEER, callId: newCallId() }))
  const got = []
  await deliver(ctx, signed, PEER, { relaysOf: async () => ["wss://1", "wss://2", "wss://3", "wss://4"], publish: (urls, ev) => { got.push(urls[0]); return [Promise.resolve("")] } })
  assert.deepEqual(got, ["wss://1", "wss://2", "wss://3"])
  await assert.rejects(deliver(ctx, signed, PEER, { relaysOf: async () => ["wss://1"], publish: () => [Promise.reject(new Error("blocked"))] }))
  await assert.rejects(deliver(ctx, signed, PEER, { relaysOf: async () => [], publish: () => [Promise.resolve("")] }))
})

test("a read-only sign-in or one that can't decrypt starts no subscription", () => {
  const net = bus()
  const r = startCalls(() => ({ session: { method: "npub", pubkey: "a".repeat(64) }, account: {} }), ["wss://inbox"], { subscribe: net.subscribe })
  assert.equal(net.subs.size, 0); assert.ok(r.reason)
})
