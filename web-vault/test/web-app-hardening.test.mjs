// Groups, voice, share and bookmarks hardening: private groups stay out of the public 10009, a share keeps the relay's
// path, the voice room listens to audio only, stops the mic on mute, caps its pass, opens idle from the strip and is
// left with the chat, and private bookmarks never go to third-party relays. Throwaway keys, fake LiveKit, fake relays.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { registerHooks } from "node:module"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { groupRef } from "../src/net/group-ref.js"
import { groupStore, writeGroupList } from "../src/net/groups-list.js"
import { editGroupList, listEntriesWithPrivate } from "../src/net/groups-list-private.js"
import { groupShareText, groupShareUrl, parseGroupLink } from "../src/net/group-link.js"
import { currentRoom, joinVoiceRoom, leaveVoiceRoomOf, MAX_TOKEN_BYTES, requestToken, TOKEN_ERRORS, voiceNet } from "../src/net/groups-voice.js"
import { fetchPrivateEntries } from "../src/net/bookmark-notes.js"
import { pool, DEFAULT_RELAYS } from "../src/net/pool.js"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { shouldAutoJoin } = await import("../src/screens/GroupVoiceRoom.jsx")

const sk = generateSecretKey(), me = getPublicKey(sk)
const crypto = {
  encrypt: async (pk, pt) => nip44.encrypt(pt, nip44.getConversationKey(sk, pk)),
  decrypt: async (pk, ct) => nip44.decrypt(ct, nip44.getConversationKey(sk, pk)),
}
const R = "wss://groups.example.com"
const ref = id => groupRef(R, id).ref

// ---- The groups list ----

test("a private or closed group joins into the 10009's encrypted part, never its public tags", async () => {
  const hidden = r => r.id === "secret"
  const out = await editGroupList(null, { joins: [{ ref: ref("open"), name: "Open" }, { ref: ref("secret"), name: "Secret" }], hidden, crypto, me })
  assert.deepEqual(out.tags, [["group", "open", R, "Open"]])
  assert.ok(!JSON.stringify(out.tags).includes("secret") && !out.content.includes("secret"), "the id isn't readable anywhere")
  assert.deepEqual(JSON.parse(await crypto.decrypt(me, out.content)), [["group", "secret", R, "Secret"]])
  const back = await listEntriesWithPrivate({ tags: out.tags, content: out.content }, { crypto, me })
  assert.deepEqual(back.map(e => e.ref.id), ["open", "secret"], "this session still lists both")
})

test("a private group already in the public tags moves into the encrypted part; a leave takes it out of both", async () => {
  const base = { id: "x", tags: [["r", "wss://keep.example"], ["group", "secret", R, "Secret"]], content: "" }
  const moved = await editGroupList(base, { hidden: r => r.id === "secret", crypto, me })
  assert.deepEqual(moved.tags, [["r", "wss://keep.example"]])
  assert.deepEqual(JSON.parse(await crypto.decrypt(me, moved.content)), [["group", "secret", R, "Secret"]])
  const left = await editGroupList({ ...base, tags: moved.tags, content: moved.content }, { leaves: [ref("secret")], crypto, me })
  assert.deepEqual(JSON.parse(await crypto.decrypt(me, left.content)), [])
})

test("no way to encrypt: a private join is refused, never written in the open", async () => {
  await assert.rejects(editGroupList(null, { joins: [{ ref: ref("secret"), name: null }], hidden: () => true, me }), /Not saved/)
  const store = groupStore({}, {}); store.joined({ ref: ref("secret"), name: "S" })
  const calls = []
  const ctx = { session: { pubkey: me, method: "nip07" }, signer: { signEvent: async () => ({}), crypto } }
  await writeGroupList({ ctx, me, published: null, checked: true, store, hidden: () => true, publish: async (c, k, tags, o) => { calls.push({ tags, content: o.content }); return { event: { tags, content: o.content } } } })
  assert.deepEqual(calls[0].tags, [], "nothing public")
  assert.ok(calls[0].content.length > 0, "the group is in the content")
})

// ---- Sharing ----

test("share text: a relay with a path is named in full; a root relay as host'id; both paste back", () => {
  const pathed = groupRef("wss://relay.example.com/groups", "pals").ref
  const lines = groupShareText("Pals", pathed, "", "").split("\n")
  assert.equal(lines[3], "wss://relay.example.com/groups'pals")
  assert.ok(groupShareUrl(pathed, "").includes(encodeURIComponent("wss://relay.example.com/groups")), "the keyless link too")
  assert.deepEqual(parseGroupLink(lines[3]).ref, pathed)
  assert.deepEqual(parseGroupLink(lines[1]).ref, pathed, "the link names the same relay")
  assert.equal(groupShareText("Pals", ref("pals"), "", "").split("\n")[3], "groups.example.com'pals")
})

// ---- Voice ----

function fakeLivekit() {
  const made = []
  const RoomEvent = { TrackPublished: "tp", TrackSubscribed: "ts", TrackUnsubscribed: "tu", ParticipantConnected: "pc", ParticipantDisconnected: "pd", ActiveSpeakersChanged: "as", Disconnected: "d" }
  class Room {
    constructor(opts) { this.opts = opts; this.handlers = {}; this.remoteParticipants = new Map(); made.push(this)
      this.localParticipant = { setMicrophoneEnabled: async () => {} } }
    on(name, fn) { this.handlers[name] = fn; return this }
    fire(name, ...a) { this.handlers[name]?.(...a) }
    async connect(url, token, o) { this.connectOpts = o }
    async disconnect() {}
  }
  return { made, mod: { Room, RoomEvent, Track: { Kind: { Audio: "audio", Video: "video" } } } }
}
const pub = kind => ({ kind, isSubscribed: false, asked: [], setSubscribed(on) { this.asked.push(on) } })
const creds = { serverUrl: "wss://lk.example", token: "t", identity: me + ":ab", canPublish: true }

test("voice: muting stops the mic track; nothing is subscribed by itself; audio is asked for, video never", async () => {
  const lk = fakeLivekit()
  const already = pub("audio"), alreadyVideo = pub("video")
  const RoomBase = lk.mod.Room
  lk.mod.Room = class extends RoomBase { constructor(o) { super(o); this.remoteParticipants.set("x", { identity: "d".repeat(64), trackPublications: new Map([["a", already], ["v", alreadyVideo]]) }) } }
  const h = await joinVoiceRoom({ livekit: lk.mod, creds, ref: ref("talk") })
  const room = lk.made[0]
  assert.equal(room.opts.publishDefaults?.stopMicTrackOnMute, true)
  assert.equal(room.connectOpts.autoSubscribe, false)
  assert.deepEqual([already.asked, alreadyVideo.asked], [[true], []], "who was there first: audio only")
  const a = pub("audio"), v = pub("video")
  room.fire("tp", a); room.fire("tp", v)
  assert.deepEqual([a.asked, v.asked], [[true], []])
  await h.leave()
})

test("voice: a pass answer over 64 KB is refused without reading it all", async () => {
  const sk2 = generateSecretKey(), pk2 = getPublicKey(sk2), signer = { signEvent: async t => finalizeEvent(t, sk2) }
  const big = "x".repeat(MAX_TOKEN_BYTES + 1)
  let pulled = 0
  voiceNet.fetch = async () => new Response(new ReadableStream({ pull(c) { pulled++; if (pulled > 100) return c.close(); c.enqueue(new TextEncoder().encode(big.slice(0, 16384))) } }), { status: 200 })
  assert.deepEqual(await requestToken({ ref: ref("talk"), signer, account: pk2 }), { ok: false, error: { kind: TOKEN_ERRORS.badResponse } })
  assert.ok(pulled < 10, `stopped early (${pulled} chunks)`)
  voiceNet.fetch = async () => new Response("{}", { status: 200, headers: { "content-length": String(MAX_TOKEN_BYTES + 1) } })
  assert.deepEqual(await requestToken({ ref: ref("talk"), signer, account: pk2 }), { ok: false, error: { kind: TOKEN_ERRORS.badResponse } })
})

test("voice: leaving a group leaves its room (and only its room); closing its chat doesn't (#3288 minimise)", async () => {
  const h = await joinVoiceRoom({ livekit: fakeLivekit().mod, creds, ref: ref("talk") })
  await leaveVoiceRoomOf(ref("other"))
  assert.equal(currentRoom(), h, "another group's chat closing leaves it alone")
  await leaveVoiceRoomOf(ref("talk"))
  assert.equal(currentRoom(), null); assert.equal(h.state.phase, "left")
  const src = readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  assert.doesNotMatch(src, /useEffect\(\(\) => \(\) => \{ leaveVoiceRoomOf\(ref\) \}/, "the chat closing keeps the room live")
  const page = readFileSync(new URL("../src/screens/groups/GroupPage.jsx", import.meta.url), "utf8")
  assert.match(page, /const gone = \(\) => \{ leaveVoiceRoomOf\(ref\);/, "leaving the group leaves its room")
})

test("voice: the presence strip opens the room idle; only Join (by an account that can sign) joins", () => {
  assert.equal(shouldAutoJoin({ autoJoin: false, canSign: true, inRoom: false, toBrowser: false }), false, "from the strip")
  assert.equal(shouldAutoJoin({ autoJoin: true, canSign: true, inRoom: false, toBrowser: false }), true, "from Join")
  assert.equal(shouldAutoJoin({ autoJoin: true, canSign: false, inRoom: false, toBrowser: false }), false)
  assert.equal(shouldAutoJoin({ autoJoin: true, canSign: true, inRoom: true, toBrowser: false }), false)
  const src = readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  assert.match(src, /<GroupPresenceStrip [^>]*onOpen=\{peekVoice\}/)
  assert.match(src, /<GroupVoiceRoom [^>]*autoJoin=\{voiceJoin\}/)
})

// ---- Bookmarks ----

test("private bookmarks: the vault first; only missing ids go out, and only to the account's own relays", async () => {
  const held = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "held" }, sk)
  const missing = "f".repeat(64)
  const asked = []
  const saved = pool.querySync
  const nav = Object.getOwnPropertyDescriptor(globalThis, "navigator")
  Object.defineProperty(globalThis, "navigator", { value: { onLine: true }, configurable: true, writable: true })
  pool.querySync = async (relays, filter) => { asked.push({ relays, filter }); return [] }
  try {
    const ctx = { account: { relays: { read: ["wss://mine.example"], write: ["wss://mine-write.example"] } }, vault: { outbox: { query: async f => (f.ids.includes(held.id) ? [held] : []) } } }
    const got = await fetchPrivateEntries(ctx, [`e:${held.id}`, `e:${missing}`])
    assert.equal(got[0].id, held.id)
    assert.equal(asked.length, 1)
    assert.deepEqual(asked[0].filter.ids, [missing], "the one held locally never leaves")
    assert.deepEqual(asked[0].relays, ["wss://mine.example", "wss://mine-write.example"])
    assert.ok(!asked[0].relays.some(u => DEFAULT_RELAYS.includes(u) && !ctx.account.relays.read.includes(u)), "no default relays")
  } finally {
    pool.querySync = saved
    if (nav) Object.defineProperty(globalThis, "navigator", nav); else delete globalThis.navigator
  }
})
