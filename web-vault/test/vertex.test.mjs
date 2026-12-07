// Follower Counts from Vertex on the web (net/vertex.js, net/followers.js), as the iPhone's VertexReputation.swift,
// NostrService.fetchVertexFollowerCount and FollowerTotal.pick: off by default, a local key only, Vertex's answer
// before any relay count, and refusals paused. Fake signer and relay throughout.
import test from "node:test"
import assert from "node:assert/strict"
import { FEEDBACK_KIND, REQUEST_KIND, RESULT_KIND, VERTEX_PUBKEY, VERTEX_RELAY, fetchVertexFollowers, forgetVertex, keptVertex, requestTemplate, setVertexLookups, vertexLookups, vertexReply } from "../src/net/vertex.js"
import { fetchFollowers, keptFollowers, keptFromVertex, totalSettled } from "../src/net/followers.js"
import { followersLabel } from "../src/components/outside-web.js"
import { PRIVACY_SECTIONS, VERTEX_SECTION, privacySwitch } from "../src/screens/settings/privacy-sections.js"
import { settingsAnswer, settingsHandlers } from "../src/napplet/settings-answer.js"

const T = "a".repeat(64), REQ = "f".repeat(64)
const result = (followers, { pubkey = VERTEX_PUBKEY, e = REQ, target = T } = {}) => ({ kind: RESULT_KIND, pubkey, tags: [["e", e]], content: JSON.stringify([{ pubkey: target, followers }]) })

const memory = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }

test("the iPhone's relay, service key and kinds", () => {
  assert.equal(VERTEX_RELAY, "wss://relay.vertexlab.io")
  assert.equal(VERTEX_PUBKEY, "b0565a0d950477811f35ff76e5981ede67a90469a97feec13dc17f36290debfe")
  assert.deepEqual([REQUEST_KIND, RESULT_KIND, FEEDBACK_KIND], [5312, 6312, 7000])
  assert.deepEqual(requestTemplate(T, () => 5000), { kind: 5312, created_at: 5, content: "", tags: [["param", "target", T], ["param", "limit", "100"]] })
})

test("the setting is off until turned on", () => {
  const s = memory()
  assert.equal(vertexLookups(s), false)
  assert.equal(setVertexLookups(true, s), true)
  assert.equal(setVertexLookups(false, s), false)
})

test("reads only Vertex's own answer to our request, about our target", () => {
  assert.deepEqual(vertexReply(result(1234), REQ, T), { followers: 1234, follows: null, top: [] })
  assert.equal(vertexReply(result(1234, { pubkey: "b".repeat(64) }), REQ, T), null, "someone else on its relay")
  assert.equal(vertexReply(result(1234, { e: "0".repeat(64) }), REQ, T), null, "another request")
  assert.deepEqual(vertexReply(result(1234, { target: "c".repeat(64) }), REQ, T), { failed: "unreadable result" })
  assert.deepEqual(vertexReply({ ...result(1), content: "nope" }, REQ, T), { failed: "unreadable result" })
  assert.deepEqual(vertexReply({ kind: 7000, pubkey: VERTEX_PUBKEY, tags: [["e", REQ], ["status", "error", "no credits"]], content: "" }, REQ, T), { failed: "no credits" })
  assert.equal(vertexReply({ kind: 7000, pubkey: VERTEX_PUBKEY, tags: [["e", REQ], ["status", "processing"]], content: "" }, REQ, T), null, "not final")
})

/** A fake Vertex relay: answers each request with `answer(request)` (an event, or null for silence). */
function fakeVertex(answer) {
  const sent = [], subs = []
  const relay = {
    subscribe: (filters, { onevent }) => { subs.push({ filters, onevent }); return { close() {} } },
    publish: async ev => { sent.push(ev); const a = answer(ev); if (a) for (const s of subs) setTimeout(() => s.onevent(a), 0) },
  }
  return { sent, subs, ensure: async () => relay }
}
const localSigner = (signed = []) => ({ method: "local", signEvent: async t => { signed.push(t); return { ...t, id: REQ, pubkey: "e".repeat(64), sig: "0" } } })
const on = () => true

test("asks Vertex with a local key and keeps the answer; listens before it sends", async () => {
  forgetVertex()
  const v = fakeVertex(() => result(4321)), signed = []
  assert.equal(await fetchVertexFollowers(T, localSigner(signed), { enabled: on, ensure: v.ensure, verify: () => true }), 4321)
  assert.deepEqual(v.subs[0].filters, [{ kinds: [6312, 7000], "#e": [REQ] }])
  assert.equal(v.sent.length, 1)
  assert.deepEqual(signed[0].tags, [["param", "target", T], ["param", "limit", "100"]])
  assert.equal(keptVertex(T), 4321)
  assert.equal(await fetchVertexFollowers(T, localSigner(signed), { enabled: on, ensure: v.ensure, verify: () => true }), 4321)
  assert.equal(v.sent.length, 1, "a kept answer spends no second request")
})

test("not asked: setting off, an extension, a bunker, or a read-only sign-in", async () => {
  forgetVertex()
  const v = fakeVertex(() => result(9))
  assert.equal(await fetchVertexFollowers(T, localSigner(), { enabled: () => false, ensure: v.ensure, verify: () => true }), null)
  for (const method of ["nip07", "nip46", "readonly"])
    assert.equal(await fetchVertexFollowers(T, { method, signEvent: async t => ({ ...t, id: REQ }) }, { enabled: on, ensure: v.ensure, verify: () => true }), null, method)
  assert.equal(v.sent.length, 0)
})

test("a refusal pauses asking for half an hour; silence doesn't", async () => {
  forgetVertex()
  let t = 0
  const now = () => t
  const silent = fakeVertex(() => null)
  assert.equal(await fetchVertexFollowers(T, localSigner(), { enabled: on, ensure: silent.ensure, verify: () => true, ms: 10, now }), null)
  const refuse = fakeVertex(() => ({ kind: 7000, pubkey: VERTEX_PUBKEY, tags: [["e", REQ], ["status", "error", "no credits"]], content: "" }))
  assert.equal(await fetchVertexFollowers(T, localSigner(), { enabled: on, ensure: refuse.ensure, verify: () => true, now }), null)
  assert.equal(refuse.sent.length, 1, "silence did not pause")
  const later = fakeVertex(() => result(5))
  t = 29 * 60_000
  assert.equal(await fetchVertexFollowers(T, localSigner(), { enabled: on, ensure: later.ensure, verify: () => true, now }), null)
  assert.equal(later.sent.length, 0, "paused")
  t = 31 * 60_000
  assert.equal(await fetchVertexFollowers(T, localSigner(), { enabled: on, ensure: later.ensure, verify: () => true, now }), 5)
})

test("an answer that fails its signature check is ignored", async () => {
  forgetVertex()
  const v = fakeVertex(() => result(77))
  assert.equal(await fetchVertexFollowers(T, localSigner(), { enabled: on, ensure: v.ensure, verify: () => false, ms: 20 }), null)
})

test("a signer that hands back something other than the request: nothing is sent", async () => {
  forgetVertex()
  const v = fakeVertex(() => result(1))
  const odd = { method: "local", signEvent: async t => ({ ...t, kind: 1, id: REQ }) }
  assert.equal(await fetchVertexFollowers(T, odd, { enabled: on, ensure: v.ensure, verify: () => true }), null)
  assert.equal(v.sent.length, 0)
})

test("the total: Vertex's answer first, relay counts after it ignored, even larger ones (FollowerTotal.pick)", async () => {
  const P = "1".repeat(64), drawn = []
  const count = async url => { await new Promise(r => setTimeout(r, url === "wss://late" ? 15 : 0)); return url === "wss://late" ? 900 : 120 }
  const vertex = async () => { await new Promise(r => setTimeout(r, 5)); return 500 }
  const n = await fetchFollowers(P, c => drawn.push(c), { relays: ["wss://early", "wss://late"], count, signer: localSigner(), vertex })
  assert.equal(n, 500)
  assert.deepEqual(drawn, [120, 500], "the relay count stands in until Vertex answers, and nothing after it")
  assert.equal(keptFollowers(P), 500)
  assert.equal(keptFromVertex(P), true)
  assert.equal(totalSettled(P, Date.now(), on), true)
})

test("no Vertex answer: the largest relay count, as before; with the setting on it is asked again next open", async () => {
  const P = "2".repeat(64)
  const n = await fetchFollowers(P, () => {}, { relays: ["wss://a", "wss://b"], count: async u => (u === "wss://a" ? 30 : 40), signer: localSigner(), vertex: async () => null })
  assert.equal(n, 40)
  assert.equal(keptFromVertex(P), false)
  assert.equal(totalSettled(P, Date.now(), () => false), true, "off: the relay count is the answer")
  assert.equal(totalSettled(P, Date.now(), on), false, "on: Vertex is still asked")
})

test("on, the profile shows Vertex's count as M in network; off, the in-web count", () => {
  assert.deepEqual(followersLabel({ inWeb: 600, total: 500, vertex: true }), { n: "500", words: "in network" })
  assert.deepEqual(followersLabel({ inWeb: 600, total: 500 }), { n: "600", words: "in web of trust" })
})

test("Settings › Appearance: the Vertex switch is live; Privacy keeps only Fanfares, off; the Reader's settings page matches", () => {
  const [fanfares] = PRIVACY_SECTIONS
  assert.deepEqual(privacySwitch(VERTEX_SECTION, { vertex: () => true }), { on: true, can: true })
  assert.deepEqual(privacySwitch(VERTEX_SECTION, { vertex: () => false }), { on: false, can: true })
  assert.deepEqual(privacySwitch(fanfares, { vertex: () => true }), { on: false, can: false })
  const W = { privacy: { sections: PRIVACY_SECTIONS, note: "n" } }
  const a = settingsAnswer("privacy", { vertex: true }, W)
  assert.deepEqual(a.sections.map(s => [s.title, s.on, s.can]), [["Check Fanfares Articles", false, false], ["Load Link Previews", false, true]])
  const set = []
  const h = settingsHandlers({ answer: () => a, keyPage: () => false, box: () => false, ctl: { set: (k, v) => set.push([k, v]) } })
  const deliver = h.find(x => x.actions[0] === "set").deliver
  assert.deepEqual(deliver({ key: "vertex", value: true }), { ok: true })
  assert.equal(deliver({ key: "vertex", value: "yes" }).ok, false)
  assert.deepEqual(deliver({ key: "linkPreviews", value: false }), { ok: true })
  assert.deepEqual(set, [["vertex", true], ["linkPreviews", false]])
})
