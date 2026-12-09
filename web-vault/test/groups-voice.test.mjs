// Group audio G5 (RESEARCH/NV_INTEROP_CALLS_2026_12_03.md §3): the relay's word on who has a room and who is in it, the
// NIP-98 token request, the token answer, and the one-room controller. The parse cases are Apple G1's
// (MediaLogicTests/GroupVoiceTests.swift, #2967), so the three apps read pyramid and Nostrord the same way.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { groupRef } from "../src/net/group-ref.js"
import { checkSigned } from "../src/net/sync.js"
import {
  AUTH_REFUSALS, authTemplate, authorizationHeader, checkAuth, credentials, currentRoom, joinVoiceRoom, participantsFilter, probeSupportsRooms,
  probeUrl, pubkeyFromIdentity, requestToken, serverUrl, TOKEN_ERRORS, tokenErrorText, tokenUrl, voiceNet, voiceParticipants, voiceSupport,
} from "../src/net/groups-voice.js"

const relayKey = "a".repeat(64), stranger = "b".repeat(64), me = "c".repeat(64)
const ref = groupRef("wss://pyramid.example/groups", "Tnq7x2ZTgrPZWFrC").ref
const ev = (kind, pubkey, tags, created_at = 1) => ({ id: "e".repeat(64), pubkey, created_at, kind, tags, content: "" })
const b64url = s => Buffer.from(s).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
const jwt = claims => `eyJhbGciOiJIUzI1NiJ9.${b64url(JSON.stringify(claims))}.sig`
const body = o => JSON.stringify(o)

// ---- 39000 ----

test("a livekit tag means a room; no tag, no room", () => {
  assert.deepEqual(voiceSupport(ev(39000, relayKey, [["d", ref.id], ["name", "runners"], ["livekit"]]), ref, relayKey),
    { hasRoom: true, supportedKinds: null, voiceOnly: false })
  assert.equal(voiceSupport(ev(39000, relayKey, [["d", ref.id], ["name", "chat"]]), ref, relayKey).hasRoom, false)
})

test("an empty supported_kinds is voice-only; listed kinds are read, junk dropped", () => {
  const s = voiceSupport(ev(39000, relayKey, [["d", ref.id], ["livekit"], ["supported_kinds"]]), ref, relayKey)
  assert.deepEqual(s.supportedKinds, []); assert.equal(s.voiceOnly, true)
  const k = voiceSupport(ev(39000, relayKey, [["d", ref.id], ["supported_kinds", "9", " 11", "x"]]), ref, relayKey)
  assert.deepEqual(k.supportedKinds, [9, 11]); assert.equal(k.voiceOnly, false)
})

test("a 39000 not signed by the relay, or while its key is unknown, or of another group, is ignored", () => {
  assert.equal(voiceSupport(ev(39000, stranger, [["d", ref.id], ["livekit"]]), ref, relayKey), null)
  assert.equal(voiceSupport(ev(39000, stranger, [["d", ref.id], ["livekit"]]), ref, ""), null)
  assert.equal(voiceSupport(ev(39000, relayKey, [["d", ref.id], ["livekit"]]), ref, ""), null, "key not known yet: wait, don't show")
  assert.equal(voiceSupport(ev(39000, relayKey, [["d", "other"], ["livekit"]]), ref, relayKey), null)
})

// ---- 39004 ----

test("participants: lowercase hex, once each, the relay's order; none is an empty room", () => {
  const upper = "F".repeat(64)
  const e = ev(39004, relayKey, [["d", ref.id], ["participant", me], ["participant", upper], ["participant", me],
    ["participant", "npub1notahexkey"], ["participant"], ["p", stranger]])
  assert.deepEqual(voiceParticipants(e, ref, relayKey), [me, "f".repeat(64)])
  assert.deepEqual(voiceParticipants(ev(39004, relayKey, [["d", ref.id]]), ref, relayKey), [])
})

test("participants not signed by the relay, of another group, or of another kind are ignored", () => {
  assert.equal(voiceParticipants(ev(39004, stranger, [["d", ref.id], ["participant", stranger]]), ref, relayKey), null)
  assert.equal(voiceParticipants(ev(39004, stranger, [["d", ref.id], ["participant", stranger]]), ref, ""), null)
  assert.equal(voiceParticipants(ev(39004, relayKey, [["d", "other"], ["participant", me]]), ref, relayKey), null)
  assert.equal(voiceParticipants(ev(39002, relayKey, [["d", ref.id], ["participant", me]]), ref, relayKey), null)
})

test("the participants filter asks by #d, and an identity maps to its first 64 characters", () => {
  assert.deepEqual(participantsFilter(ref), { kinds: [39004], "#d": [ref.id] })
  assert.equal(pubkeyFromIdentity(me + ":x7"), me)
  assert.equal(pubkeyFromIdentity(me.toUpperCase() + "ab"), me)
  assert.equal(pubkeyFromIdentity("alice:x7"), null)
  assert.equal(pubkeyFromIdentity(me.slice(0, 63)), null)
})

// ---- URLs ----

test("the token and probe URLs are at the host root", () => {
  assert.equal(probeUrl(ref), "https://pyramid.example/.well-known/nip29/livekit")
  assert.equal(tokenUrl(ref), "https://pyramid.example/.well-known/nip29/livekit/Tnq7x2ZTgrPZWFrC")
  assert.equal(tokenUrl({ relay: "wss://relay.example:4443", id: "g" }), "https://relay.example:4443/.well-known/nip29/livekit/g")
  assert.equal(probeUrl({ relay: "ws://127.0.0.1:7777", id: "g" }), "http://127.0.0.1:7777/.well-known/nip29/livekit")
})

test("the token URL refuses a bad id or scheme; the probe counts only a non-HTML 2xx", () => {
  assert.equal(tokenUrl({ relay: "wss://r.example", id: "a/../b" }), null)
  assert.equal(tokenUrl({ relay: "https://r.example", id: "g" }), null)
  assert.equal(probeSupportsRooms(204, null), true)
  assert.equal(probeSupportsRooms(200, "text/plain"), true)
  assert.equal(probeSupportsRooms(200, "text/html; charset=utf-8"), false)
  assert.equal(probeSupportsRooms(404, null), false)
})

// ---- NIP-98 ----

test("auth tags and the header", () => {
  const url = tokenUrl(ref)
  assert.deepEqual(authTemplate(url, 5), { kind: 27235, content: "", created_at: 5, tags: [["u", url], ["method", "GET"]] })
  const signed = { kind: 27235, note: "é" }
  const h = authorizationHeader(signed)
  assert.ok(h.startsWith("Nostr "))
  assert.deepEqual(JSON.parse(Buffer.from(h.slice(6), "base64").toString("utf8")), signed)
})

test("checkAuth: the account passes; the mesh key, a wrong kind, URL, method or time are refused", () => {
  const url = tokenUrl(ref), now = 1_800_000_000, tags = [["u", url], ["method", "GET"]]
  const meshKey = "d".repeat(64)
  assert.equal(checkAuth(ev(27235, me, tags, now + 30), me.toUpperCase(), url, now), null)
  assert.equal(checkAuth(ev(27235, meshKey, tags, now), me, url, now), AUTH_REFUSALS.wrongSigner)
  assert.equal(checkAuth(ev(27235, meshKey, tags, now), "", url, now), AUTH_REFUSALS.wrongSigner)
  assert.equal(checkAuth(ev(24242, me, tags, now), me, url, now), AUTH_REFUSALS.wrongKind)
  assert.equal(checkAuth(ev(27235, me, [["u", url.replace(ref.id, "other")], ["method", "GET"]], now), me, url, now), AUTH_REFUSALS.wrongUrl)
  assert.equal(checkAuth(ev(27235, me, [["u", url], ["method", "POST"]], now), me, url, now), AUTH_REFUSALS.wrongUrl)
  assert.equal(checkAuth(ev(27235, me, tags, now - 61), me, url, now), AUTH_REFUSALS.stale)
})

// ---- Token response ----

test("pyramid's answer is a full pass; a listen-only grant is flagged; both field spellings are taken", () => {
  const token = jwt({ sub: me + ":Qx", video: { roomJoin: true, room: ref.id } })
  assert.deepEqual(credentials(200, body({ server_url: "wss://livekit.pyramid.example", participant_token: token }), me),
    { ok: true, creds: { serverUrl: "wss://livekit.pyramid.example", token, identity: me + ":Qx", canPublish: true } })
  const listen = credentials(200, body({ url: "https://lk.example/", token: jwt({ sub: me + "zz", video: { roomJoin: true, canPublish: false } }) }), me)
  assert.equal(listen.creds.canPublish, false)
  assert.equal(listen.creds.serverUrl, "wss://lk.example", "https becomes wss, trailing slash dropped")
  assert.equal(credentials(200, body({ serverUrl: "wss://lk.example", token: jwt({ sub: me }) }), me).creds.serverUrl, "wss://lk.example")
})

test("a pass for someone else, an unsafe server, missing fields or a bad JWT are refused", () => {
  const bad = { ok: false, error: { kind: TOKEN_ERRORS.badResponse } }
  assert.deepEqual(credentials(200, body({ server_url: "wss://lk.example", participant_token: jwt({ sub: stranger + ":ab" }) }), me), bad)
  for (const server of ["ws://lk.example", "wss://127.0.0.1:7880", "wss://abc.fips", "http://lk.example", "not a url"])
    assert.deepEqual(credentials(200, body({ server_url: server, participant_token: jwt({ sub: me }) }), me), bad, server)
  assert.equal(credentials(200, body({ server_url: "ws://127.0.0.1:7880", participant_token: jwt({ sub: me }) }), me, { allowLoopback: true }).creds.serverUrl, "ws://127.0.0.1:7880")
  assert.deepEqual(credentials(200, body({ server_url: "wss://lk.example" }), me), bad)
  assert.deepEqual(credentials(200, body({ server_url: "wss://lk.example", participant_token: "nope" }), me), bad)
  assert.deepEqual(credentials(200, "<html>", me), bad)
  assert.equal(serverUrl("wss://LK.example/"), "wss://lk.example")
})

test("refusals keep the relay's words, never an HTML page", () => {
  assert.deepEqual(credentials(403, "not allowed to access livekit for this group", me),
    { ok: false, error: { kind: "refused", reason: "Not allowed to access livekit for this group" } })
  assert.deepEqual(credentials(403, "<!DOCTYPE html><html>nope</html>", me), { ok: false, error: { kind: "refused", reason: "The relay turned it down." } })
  assert.deepEqual(credentials(401, "invalid signature", me), { ok: false, error: { kind: "authRejected", reason: "Invalid signature" } })
  assert.deepEqual(credentials(404, "", me), { ok: false, error: { kind: "noGroup" } })
  assert.deepEqual(credentials(502, "", me), { ok: false, error: { kind: "server", status: 502 } })
  assert.equal(tokenErrorText({ kind: "noGroup" }, "pyramid.example"), "pyramid.example doesn't know this group.")
})

// ---- Asking for a pass ----

test("requestToken signs a NIP-98 GET with the account signer and sends it to the exact URL", async () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  let seen = null
  voiceNet.fetch = async (url, init) => { seen = { url, init }; return { status: 200, text: async () => body({ server_url: "wss://lk.example", participant_token: jwt({ sub: pk + ":ab" }) }) } }
  const r = await requestToken({ ref, signer: { signEvent: async t => finalizeEvent(t, sk) }, account: pk, checkSigned })
  assert.equal(r.ok, true)
  assert.equal(r.creds.identity, pk + ":ab")
  assert.equal(seen.url, tokenUrl(ref))
  assert.equal(seen.init.method, "GET")
  const auth = JSON.parse(Buffer.from(seen.init.headers.Authorization.slice(6), "base64").toString())
  assert.equal(auth.kind, 27235); assert.equal(auth.pubkey, pk)
  assert.deepEqual(auth.tags, [["u", tokenUrl(ref)], ["method", "GET"]])
})

test("requestToken never sends an auth signed by another key (the mesh key): nothing is fetched", async () => {
  const account = getPublicKey(generateSecretKey()), mesh = generateSecretKey()
  let fetched = 0
  voiceNet.fetch = async () => { fetched++; return { status: 200, text: async () => "" } }
  const r = await requestToken({ ref, signer: { signEvent: async t => finalizeEvent(t, mesh) }, account, checkSigned })
  assert.deepEqual(r, { ok: false, error: { kind: "notSigned" } })
  // Without checkSigned, checkAuth alone still refuses it.
  const r2 = await requestToken({ ref, signer: { signEvent: async t => finalizeEvent(t, mesh) }, account })
  assert.deepEqual(r2, { ok: false, error: { kind: "notSigned" } })
  assert.equal(fetched, 0)
  assert.deepEqual(await requestToken({ ref, signer: { readOnly: true }, account }), { ok: false, error: { kind: "readOnly" } })
})

test("requestToken: an unreachable relay is a network failure, a 403 keeps the reason", async () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk), signer = { signEvent: async t => finalizeEvent(t, sk) }
  voiceNet.fetch = async () => { throw new TypeError("Failed to fetch") }
  assert.deepEqual(await requestToken({ ref, signer, account: pk }), { ok: false, error: { kind: "network" } })
  voiceNet.fetch = async () => ({ status: 403, text: async () => "not allowed to access livekit for this group" })
  assert.equal((await requestToken({ ref, signer, account: pk })).error.reason, "Not allowed to access livekit for this group")
})

// ---- The room ----

/** livekit-client's shape, in memory: what the controller calls and the events it listens to. */
function fakeLivekit({ failConnect = false, micError = null } = {}) {
  const made = []
  const RoomEvent = { TrackSubscribed: "ts", TrackUnsubscribed: "tu", ParticipantConnected: "pc", ParticipantDisconnected: "pd", ActiveSpeakersChanged: "as", Disconnected: "d", TrackPublished: "tp", TrackUnpublished: "tup", TrackMuted: "tm", TrackUnmuted: "tun" }
  class Room {
    constructor(opts) { this.opts = opts; this.handlers = {}; this.remoteParticipants = new Map(); this.mic = []; this.disconnected = 0; made.push(this)
      this.localParticipant = { setMicrophoneEnabled: async on => { if (micError) throw micError; this.mic.push(on) }, setCameraEnabled: () => { throw new Error("no camera ever") } } }
    on(name, fn) { this.handlers[name] = fn; return this }
    fire(name, ...a) { this.handlers[name]?.(...a) }
    async connect(url, token, o) { this.url = url; this.token = token; this.connectOpts = o; if (failConnect) throw new Error("no") }
    async disconnect() { this.disconnected++ }
  }
  return { made, mod: { Room, RoomEvent, Track: { Kind: { Audio: "audio", Video: "video" } } } }
}
const creds = (canPublish = true) => ({ serverUrl: "wss://lk.example", token: "t", identity: me + ":ab", canPublish })

test("a full pass joins muted (no microphone asked); unmute and mute; leave disconnects once", async () => {
  const lk = fakeLivekit(), states = []
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(true), ref, onChange: s => states.push(s) })
  const room = lk.made[0]
  assert.equal(room.url, "wss://lk.example")
  assert.deepEqual(room.mic, [], "joining never turns the microphone on")
  assert.equal(h.state.phase, "live"); assert.equal(h.state.muted, true)
  assert.deepEqual(h.state.here, [me])
  await h.setMuted(false); assert.deepEqual(room.mic, [true]); assert.equal(h.state.muted, false)
  await h.setMuted(true); assert.deepEqual(room.mic, [true, false]); assert.equal(h.state.muted, true)
  room.remoteParticipants.set("x", { identity: stranger + ":zz" }); room.fire("pc")
  assert.deepEqual(h.state.here, [me, stranger])
  room.fire("as", [{ identity: stranger + ":zz" }]); assert.deepEqual(h.state.speakers, [stranger])
  await h.leave(); await h.leave()
  assert.equal(room.disconnected, 1); assert.equal(h.state.phase, "left"); assert.equal(currentRoom(), null)
  assert.equal(states.at(-1).phase, "left")
})

test("a listen-only pass joins muted and can't unmute", async () => {
  const lk = fakeLivekit()
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(false), ref })
  assert.deepEqual(lk.made[0].mic, [])
  assert.equal(h.state.muted, true); assert.equal(h.state.canPublish, false)
  await h.setMuted(false)
  assert.deepEqual(lk.made[0].mic, []); assert.equal(h.state.muted, true)
  await h.leave()
})

test("one room: joining another leaves the first; a refused microphone still listens; a failed connect says so", async () => {
  const lk = fakeLivekit()
  const a = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref })
  const b = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref })
  assert.equal(lk.made[0].disconnected, 1); assert.equal(a.state.phase, "left"); assert.equal(currentRoom(), b)
  await b.leave()
  const denied = Object.assign(new Error("denied"), { name: "NotAllowedError" })
  const c = await joinVoiceRoom({ livekit: fakeLivekit({ micError: denied }).mod, creds: creds(), ref })
  assert.equal(c.state.phase, "live"); assert.equal(c.state.muted, true); assert.equal(c.state.reason, "")
  await c.setMuted(false) // the first Unmute asks, and is refused
  assert.equal(c.state.muted, true); assert.match(c.state.reason, /didn't allow the microphone/)
  await c.leave()
  const d = await joinVoiceRoom({ livekit: fakeLivekit({ failConnect: true }).mod, creds: creds(), ref })
  assert.equal(d.state.phase, "failed"); assert.equal(currentRoom(), null)
})

test("audio only: a subscribed video track is never attached", async () => {
  const lk = fakeLivekit()
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref })
  let attached = 0
  lk.made[0].fire("ts", { kind: "video", attach: () => { attached++ } }, { trackSid: "v" })
  assert.equal(attached, 0)
  await h.leave()
})

test("others' microphones: micOn follows LiveKit's isMicrophoneEnabled on mute, unmute, unpublish (Apple #3293)", async () => {
  const lk = fakeLivekit(), states = []
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref, onChange: s => states.push(s) })
  const room = lk.made[0]
  assert.deepEqual(h.state.micOn, [])
  const s = { identity: stranger + ":zz", isMicrophoneEnabled: true }
  room.remoteParticipants.set("x", s); room.fire("pc")
  assert.deepEqual(h.state.micOn, [stranger])
  s.isMicrophoneEnabled = false; room.fire("tm", {}, s)
  assert.deepEqual(h.state.micOn, []); assert.deepEqual(states.at(-1).micOn, [], "the screen hears it")
  s.isMicrophoneEnabled = true; room.fire("tun", {}, s); assert.deepEqual(h.state.micOn, [stranger])
  s.isMicrophoneEnabled = false; room.fire("tup", {}, s); assert.deepEqual(h.state.micOn, [])
  room.remoteParticipants.set("me", { identity: me + ":other-tab", isMicrophoneEnabled: true }); room.fire("pc")
  assert.deepEqual(h.state.micOn, [], "ours is `muted`, never micOn")
  await h.leave()
})
