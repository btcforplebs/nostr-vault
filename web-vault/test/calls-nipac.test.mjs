// Calls W1: NIP-AC event structure (nips#2301 E1-E18) and gift-wrap round trips (W1-W17), throwaway keys only.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { KIND, WRAP_KIND, signalTemplate, signSignal, wrapSignal, unwrapSignal, parseSignal, serializeCandidate, parseCandidate, newCallId } from "../src/net/calls/nipac.js"

const A = generateSecretKey(), B = generateSecretKey(), C = generateSecretKey()
const pk = sk => getPublicKey(sk)
const signerOf = sk => ({ signEvent: async t => finalizeEvent(t, sk) })
const cryptoOf = sk => ({ decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)) })
const tag = (ev, name) => ev.tags.filter(t => t[0] === name)
const SDP = "v=0\r\no=- 4611731400430051336 2 IN IP4 127.0.0.1\r\ns=-\r\na=fingerprint:sha-256 AB:CD\r\na=ice-pwd:x/y+z=\"q\"\\\r\n"
const id = newCallId()

const signal = (type, opts = {}) => signSignal(signerOf(A), pk(A), signalTemplate(type, { to: pk(B), callId: id, ...opts }))

test("E1-E6: each kind carries p, call-id and alt; only the offer has call-type", async () => {
  const offer = await signal("offer", { content: SDP, callType: "video" })
  assert.equal(offer.kind, 25050); assert.equal(offer.content, SDP)
  assert.deepEqual(tag(offer, "call-type"), [["call-type", "video"]])
  for (const [type, kind] of Object.entries(KIND)) {
    const ev = await signal(type, { content: type === "offer" ? SDP : "", callType: "voice" })
    assert.equal(ev.kind, kind)
    assert.deepEqual(tag(ev, "p"), [["p", pk(B)]], `${type} p`)
    assert.deepEqual(tag(ev, "call-id"), [["call-id", id]], `${type} call-id (E9)`)
    assert.equal(tag(ev, "alt").length, 1, `${type} alt`)
    assert.equal(tag(ev, "call-type").length, type === "offer" ? 1 : 0, `${type} call-type`)
  }
})

test("an offer needs voice or video, a call-id must be a UUID and p a hex key", () => {
  assert.throws(() => signalTemplate("offer", { to: pk(B), callId: id, content: SDP }))
  assert.throws(() => signalTemplate("answer", { to: pk(B), callId: "not-a-uuid" }))
  assert.throws(() => signalTemplate("answer", { to: "npub1x", callId: id }))
  assert.throws(() => signalTemplate("dance", { to: pk(B), callId: id }))
})

test("E7/E10/E16: one p for a one-to-one call; a group lists every callee", () => {
  assert.equal(tag(signalTemplate("offer", { to: pk(B), callId: id, callType: "voice" }), "p").length, 1)
  assert.equal(tag(signalTemplate("offer", { to: [pk(B), pk(C)], callId: id, callType: "voice" }), "p").length, 2)
})

test("E17/E18: a candidate serializes and parses back, quotes and backslashes intact", () => {
  const c = { candidate: 'candidate:842163049 1 udp 1677729535 203.0.113.1 44323 typ srflx raddr 0.0.0.0 rport 0 generation 0 x="\\"', sdpMid: "0", sdpMLineIndex: 0 }
  assert.deepEqual(parseCandidate(serializeCandidate(c)), c)
  assert.equal(parseCandidate("{}"), null)
  assert.equal(parseCandidate("not json"), null)
})

test("W1/W3-W7/W15/W16: every signal round-trips through a 21059 wrap with its content and a valid signature", async () => {
  for (const type of Object.keys(KIND)) {
    const content = type === "ice" ? serializeCandidate({ candidate: "candidate:1 1 udp 1 203.0.113.9 5000 typ srflx", sdpMid: "0", sdpMLineIndex: 0 }) : type === "reject" ? "busy" : type === "hangup" ? "" : SDP
    const signed = await signal(type, { content, callType: "voice" })
    const wrap = wrapSignal(signed, pk(B))
    assert.equal(wrap.kind, WRAP_KIND)
    assert.deepEqual(wrap.tags, [["p", pk(B)]])
    assert.ok(!JSON.stringify(wrap).includes("call-id") && !wrap.content.includes(SDP.slice(0, 10)), "nothing readable outside")
    const got = await unwrapSignal(wrap, cryptoOf(B))
    assert.equal(got.type, type); assert.equal(got.content, content); assert.equal(got.from, pk(A)); assert.equal(got.callId, id)
    assert.deepEqual(got.to, [pk(B)])
  }
})

test("W2: a third party can't open a wrap meant for someone else", async () => {
  const wrap = wrapSignal(await signal("offer", { content: SDP, callType: "voice" }), pk(B))
  assert.equal(await unwrapSignal(wrap, cryptoOf(C)), null)
})

test("W13/W14: a wrap is signed by a throwaway key, a new one each time", async () => {
  const signed = await signal("hangup")
  const w1 = wrapSignal(signed, pk(B)), w2 = wrapSignal(signed, pk(B))
  assert.notEqual(w1.pubkey, pk(A)); assert.notEqual(w1.pubkey, w2.pubkey)
})

test("a forged inner event (bad signature, swapped author, missing tags) is refused", async () => {
  const signed = await signal("offer", { content: SDP, callType: "voice" })
  assert.equal(parseSignal({ ...signed, content: "v=0 changed" }), null)
  assert.equal(parseSignal({ ...signed, pubkey: pk(C) }), null)
  const noCallId = await signSignal(signerOf(A), pk(A), { kind: 25053, created_at: Math.floor(Date.now() / 1000), tags: [["p", pk(B)]], content: "" })
  assert.equal(parseSignal(noCallId), null)
  const offerNoType = await signSignal(signerOf(A), pk(A), { kind: 25050, created_at: Math.floor(Date.now() / 1000), tags: [["p", pk(B)], ["call-id", id]], content: SDP })
  assert.equal(parseSignal(offerNoType), null)
  // A 21059 whose plaintext isn't an event, and a wrap of another kind.
  const sk = generateSecretKey()
  const junk = finalizeEvent({ kind: WRAP_KIND, created_at: 1, tags: [["p", pk(B)]], content: nip44.encrypt("hello", nip44.getConversationKey(sk, pk(B))) }, sk)
  assert.equal(await unwrapSignal(junk, cryptoOf(B)), null)
  assert.equal(await unwrapSignal({ ...junk, kind: 1059 }, cryptoOf(B)), null)
})

test("a signer that signs as another account, or changes the signal, is refused", async () => {
  const t = signalTemplate("hangup", { to: pk(B), callId: id })
  await assert.rejects(signSignal(signerOf(C), pk(A), t), e => e.wrongAccount)
  await assert.rejects(signSignal({ signEvent: async x => finalizeEvent({ ...x, content: "changed" }, A) }, pk(A), t))
})
