// NIP-29 "Live audio/video (AV) spaces" (29.md) for the web (group audio G5, RESEARCH/NV_INTEROP_CALLS_2026_12_03.md
// §3): a group whose relay-signed 39000 has a `livekit` tag has a voice room, the relay lists who is in it in a
// relay-signed 39004, and a member gets a LiveKit token from the group's own relay with a NIP-98 (kind 27235) GET.
// Apple twin (the reference): Models/Groups/GroupVoice.swift + MediaLogicTests/GroupVoiceTests.swift (G1 #2967); the
// cases in test/groups-voice.test.mjs are its cases. Matches pyramid (groups/livekit.go) and Nostrord.
//
// The parsing and the token are pure (no socket); the room itself (livekit-client) is the bottom of this file and is
// loaded only when someone joins (screens/GroupVoiceRoom.jsx), so the boot bundle and the napplets never carry it.
// Rules:
// - 39000 and 39004 count only when the relay's own NIP-11 key signed them (groups.js relaySigner): a 39000 from
//   anyone else could put a fake Join bar on a group, a 39004 fake faces in it.
// - The token is asked for with the ACCOUNT's signer (key in the browser, NIP-07 or bunker), never the mesh key: a
//   voice room is joined as the person, never as a device, and the mesh key would tie the device to the room.
//   checkAuth refuses an auth event signed by anyone but the signed-in account before it leaves the page.
// - The LiveKit server must be a public wss:// (no mesh, no loopback, no plain ws), as a group relay must.
// - Audio only: no camera track is ever made. A listen-only pass (pyramid gives one to a non-member of a public group)
//   joins with the microphone off and no way to turn it on.
import { groupKey, groupRelay, isValidGroupId, relayReason } from "./group-ref.js"
import { REACTION_TOPIC, decodeRoomReaction, encodeRoomReaction } from "./voice-reactions.js"
import { NOWPLAYING_TOPIC, decodeNowPlaying, encodeNowPlaying, keepPresent, withNowPlaying } from "./room-nowplaying.js"
import { roomMusic } from "./room-music.js"
import { holdPlayerForRoom } from "../readers/player-guard.js"

export const VOICE_KINDS = Object.freeze({ participants: 39004, auth: 27235 })
/** pyramid refuses an auth event more than 60 s from its clock. */
export const AUTH_WINDOW = 60

const HEX64 = /^[0-9a-f]{64}$/
const tagValue = (ev, name) => ev?.tags?.find(t => Array.isArray(t) && t.length >= 2 && t[0] === name)?.[1]
const hexKey = k => { const v = String(k ?? "").toLowerCase(); return HEX64.test(v) ? v : "" }
/** Signed by the relay's own key (`relayKey`: its NIP-11 `self`/`pubkey`; "" while unknown: wait, don't show). */
const byRelay = (ev, relayKey) => !!hexKey(relayKey) && ev?.pubkey === hexKey(relayKey)

// ---- Relay events (relay-signed only) ----

/**
 * The voice room of `ref`'s group from its 39000: { hasRoom, supportedKinds, voiceOnly }. `supportedKinds` is null when
 * the tag is absent (every kind); present but empty means a voice room with no text chat. null unless the relay's own
 * key signed it and its `d` is the group id.
 */
export function voiceSupport(ev, ref, relayKey) {
  if (ev?.kind !== 39000 || tagValue(ev, "d") !== ref?.id || !byRelay(ev, relayKey)) return null
  const hasRoom = ev.tags.some(t => Array.isArray(t) && t[0] === "livekit")
  const tag = ev.tags.find(t => Array.isArray(t) && t[0] === "supported_kinds")
  const supportedKinds = tag ? tag.slice(1).map(v => String(v).trim()).filter(v => /^\d+$/.test(v)).map(Number) : null
  return { hasRoom, supportedKinds, voiceOnly: Array.isArray(supportedKinds) && supportedKinds.length === 0 }
}

/**
 * Who is live in `ref`'s room from its 39004: lowercase 64-hex pubkeys, each once, in the relay's order. Zero
 * `participant` tags is an empty room ([]). null unless the relay's own key signed it and its `d` is the group id.
 */
export function voiceParticipants(ev, ref, relayKey) {
  if (ev?.kind !== VOICE_KINDS.participants || tagValue(ev, "d") !== ref?.id || !byRelay(ev, relayKey)) return null
  const seen = new Set(), out = []
  for (const t of ev.tags) {
    if (!Array.isArray(t) || t.length < 2 || t[0] !== "participant") continue
    const pk = String(t[1]).toLowerCase()
    if (!HEX64.test(pk) || seen.has(pk)) continue
    seen.add(pk)
    out.push(pk)
  }
  return out
}

/** The live 39004 of `ref`'s group (it carries `d`, not `h`). */
export const participantsFilter = ref => ({ kinds: [VOICE_KINDS.participants], "#d": [ref.id] })

/** The pubkey of a LiveKit participant: the first 64 characters of its identity (the relay appends a random suffix, so
 *  one person can join twice). null when they are not 64 hex. */
export function pubkeyFromIdentity(identity) {
  const p = String(identity ?? "").slice(0, 64).toLowerCase()
  return HEX64.test(p) ? p : null
}

// ---- Token endpoint URLs ----

/** `wss://` -> `https://`; `ws://` (the local test relay only) -> `http://`. The well-known path is at the host root,
 *  whatever path the relay's websocket uses. */
function httpBase(relay) {
  let u
  try { u = new URL(String(relay ?? "")) } catch { return null }
  const scheme = u.protocol === "wss:" ? "https" : u.protocol === "ws:" ? "http" : null
  if (!scheme || !u.hostname) return null
  return `${scheme}://${u.host.toLowerCase()}`
}

/** `https://<relay host>/.well-known/nip29/livekit`: 204 when the relay hosts voice rooms. */
export function probeUrl(ref) {
  const base = httpBase(ref?.relay)
  return base ? `${base}/.well-known/nip29/livekit` : null
}

/** `https://<relay host>/.well-known/nip29/livekit/<group-id>`. This exact string is the auth event's `u`: pyramid
 *  compares it byte for byte. */
export function tokenUrl(ref) {
  const base = httpBase(ref?.relay)
  return base && isValidGroupId(ref?.id) ? `${base}/.well-known/nip29/livekit/${ref.id}` : null
}

/** Whether the probe's answer means the relay hosts rooms: a 2xx that isn't an HTML page (catch-all landing pages
 *  answer 200 to every path; relay29.notoshi.win does). */
export function probeSupportsRooms(status, contentType) {
  if (!(status >= 200 && status <= 299)) return false
  return !String(contentType ?? "").toLowerCase().includes("text/html")
}

// ---- NIP-98 request ----

/** The kind 27235 template for `url`, to be signed by the account. */
export const authTemplate = (url, now = Math.floor(Date.now() / 1000)) =>
  ({ kind: VOICE_KINDS.auth, content: "", created_at: now, tags: [["u", url], ["method", "GET"]] })

/** The `Authorization` header value for a signed auth event. */
export function authorizationHeader(signed) {
  const json = JSON.stringify(signed)
  const bytes = new TextEncoder().encode(json)
  let bin = ""
  for (const b of bytes) bin += String.fromCharCode(b)
  return "Nostr " + btoa(bin)
}

/** Why a signed auth event must not be sent (GroupVoice.AuthRefusal). */
export const AUTH_REFUSALS = Object.freeze({
  wrongKind: "wrongKind",
  /** Signed by a key other than the account's: the mesh key, or another account. */
  wrongSigner: "wrongSigner",
  wrongUrl: "wrongUrl",
  stale: "stale",
})

/** Checks a signed auth event before it leaves the page: kind 27235, signed by `account`, `u` = `url`, `method` GET,
 *  inside pyramid's ±60 s window. -> null, or an AUTH_REFUSALS value. */
export function checkAuth(ev, account, url, now = Math.floor(Date.now() / 1000)) {
  if (ev?.kind !== VOICE_KINDS.auth) return AUTH_REFUSALS.wrongKind
  const me = hexKey(account)
  if (!me || ev.pubkey !== me) return AUTH_REFUSALS.wrongSigner
  if (tagValue(ev, "u") !== url || String(tagValue(ev, "method") ?? "").toUpperCase() !== "GET") return AUTH_REFUSALS.wrongUrl
  if (Math.abs(ev.created_at - now) > AUTH_WINDOW) return AUTH_REFUSALS.stale
  return null
}

// ---- Token response ----

/** What can go wrong getting a pass (GroupVoice.TokenError): { kind, reason? | status? }. */
export const TOKEN_ERRORS = Object.freeze({ refused: "refused", noGroup: "noGroup", authRejected: "authRejected", badResponse: "badResponse", server: "server" })

/** LiveKit takes `wss://` or `https://`; either becomes `wss://` and must pass the same refusals as a group relay (no
 *  mesh, no loopback, no plain ws). -> the url, or null. */
export function serverUrl(raw, { allowLoopback = false } = {}) {
  let v = String(raw ?? "").trim()
  if (/^https:\/\//i.test(v)) v = "wss://" + v.slice("https://".length)
  const r = groupRelay(v, { allowLoopback })
  return r.error ? null : r.url
}

/** The payload of a JWT (`header.payload.signature`, base64url). The signature is LiveKit's to check; the page only
 *  reads `sub` and the grants. */
export function jwtClaims(token) {
  const parts = String(token ?? "").split(".")
  if (parts.length !== 3) return null
  try {
    let b64 = parts[1].replace(/-/g, "+").replace(/_/g, "/")
    while (b64.length % 4) b64 += "="
    const bin = atob(b64)
    const obj = JSON.parse(new TextDecoder().decode(Uint8Array.from(bin, c => c.charCodeAt(0))))
    return obj && typeof obj === "object" && !Array.isArray(obj) ? obj : null
  } catch { return null }
}

/** A refusal body as a person reads it: plain text (pyramid sends "not allowed to access livekit for this group"),
 *  never an HTML page. */
function reason(body) {
  const text = String(body ?? "").slice(0, 400)
  if (/<html|<!doctype/i.test(text)) return relayReason("")
  return relayReason(text.slice(0, 200))
}

/**
 * Reads the token endpoint's answer. -> { ok: true, creds: { serverUrl, token, identity, canPublish } } or
 * { ok: false, error: { kind, reason?, status? } }. Both field spellings are taken: pyramid's
 * `server_url`/`participant_token` and `url`/`serverUrl`/`token` (Nostrord). The JWT's `sub` must start with `account`:
 * a pass for anyone else is refused, not used. `canPublish` false is a listen-only pass (LiveKit's default when the
 * grant omits it is true).
 */
export function credentials(status, body, account, { allowLoopback = false } = {}) {
  const fail = error => ({ ok: false, error })
  if (status === 401) return fail({ kind: TOKEN_ERRORS.authRejected, reason: reason(body) })
  if (status === 403) return fail({ kind: TOKEN_ERRORS.refused, reason: reason(body) })
  if (status === 404) return fail({ kind: TOKEN_ERRORS.noGroup })
  if (!(status >= 200 && status <= 299)) return fail({ kind: TOKEN_ERRORS.server, status })
  let obj
  try { obj = JSON.parse(String(body ?? "")) } catch { return fail({ kind: TOKEN_ERRORS.badResponse }) }
  const first = keys => { for (const k of keys) { const v = typeof obj?.[k] === "string" ? obj[k].trim() : ""; if (v) return v } return "" }
  const token = first(["participant_token", "token"])
  const server = serverUrl(first(["server_url", "serverUrl", "url"]), { allowLoopback })
  const claims = token ? jwtClaims(token) : null
  const identity = typeof claims?.sub === "string" ? claims.sub : ""
  const owner = pubkeyFromIdentity(identity)
  if (!token || !server || !owner || owner !== hexKey(account)) return fail({ kind: TOKEN_ERRORS.badResponse })
  const canPublish = typeof claims.video?.canPublish === "boolean" ? claims.video.canPublish : true
  return { ok: true, creds: { serverUrl: server, token, identity, canPublish } }
}

/** What a person reads for a failed pass. */
export function tokenErrorText(error, host = "The group's relay") {
  switch (error?.kind) {
    case TOKEN_ERRORS.refused: return error.reason
    case TOKEN_ERRORS.noGroup: return `${host} doesn't know this group.`
    case TOKEN_ERRORS.authRejected: return `${host} didn't take the sign-in: ${error.reason}`
    case TOKEN_ERRORS.server: return `${host} answered ${error.status}.`
    case "notSigned": return "Not signed."
    case "readOnly": return "This account can't sign, so it can't join voice rooms."
    case "network": return `Can't reach ${host}.`
    default: return `${host} sent back something that isn't a voice room pass.`
  }
}

// ---- Asking for a pass ----

/** The fetch the token request uses (tests replace it). */
export const voiceNet = { fetch: (...a) => globalThis.fetch(...a) }
/** The most of a token answer read: a LiveKit pass is a JWT of a few hundred bytes. */
export const MAX_TOKEN_BYTES = 64 * 1024

/** A response's text, up to `max` bytes; null when it is longer (the rest is never read). */
export async function cappedText(res, max = MAX_TOKEN_BYTES) {
  if (Number(res.headers?.get?.("content-length") || 0) > max) return null
  const reader = res.body?.getReader?.()
  if (!reader) { const t = await res.text(); return new TextEncoder().encode(t).byteLength > max ? null : t }
  const chunks = []
  let size = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    size += value.byteLength
    if (size > max) { try { await reader.cancel() } catch {} return null }
    chunks.push(value)
  }
  const all = new Uint8Array(size)
  let at = 0
  for (const c of chunks) { all.set(c, at); at += c.byteLength }
  return new TextDecoder().decode(all)
}

/**
 * Signs a NIP-98 GET with the account's signer and asks `ref`'s relay for a LiveKit pass. `signer` is the session's
 * account signer (ctx.signer); `account` the signed-in pubkey. `checkSigned` (sync.js) verifies the signature and that
 * the signer signed what it was given as `account`. -> credentials()'s result, or { ok: false, error: { kind } }.
 */
export async function requestToken({ ref, signer, account, checkSigned, allowLoopback = false, now = () => Math.floor(Date.now() / 1000) }) {
  const url = tokenUrl(ref)
  if (!url) return { ok: false, error: { kind: TOKEN_ERRORS.badResponse } }
  if (!signer || signer.readOnly) return { ok: false, error: { kind: "readOnly" } }
  const template = authTemplate(url, now())
  let signed
  try {
    signed = await signer.signEvent(template)
    if (checkSigned) signed = checkSigned(signed, template, hexKey(account))
  } catch { return { ok: false, error: { kind: "notSigned" } } }
  if (checkAuth(signed, account, url, now())) return { ok: false, error: { kind: "notSigned" } }
  let res, body
  try {
    res = await voiceNet.fetch(url, { method: "GET", headers: { Authorization: authorizationHeader(signed) }, credentials: "omit", referrerPolicy: "no-referrer" })
    body = await cappedText(res)
  } catch { return { ok: false, error: { kind: "network" } } }
  if (body === null) return { ok: false, error: { kind: TOKEN_ERRORS.badResponse } }
  return credentials(res.status, body, account, { allowLoopback })
}

// ---- The room (one at a time) ----

/**
 * One LiveKit room, audio only. `livekit` is the livekit-client module (passed in so tests use a fake and the boot
 * bundle never imports it). `onChange(state)` gets { phase: "connecting" | "live" | "left" | "failed", reason, muted,
 * canPublish, speakers: [pubkey], here: [pubkey], micOn: [pubkey] } after every change. `micOn`: the others whose
 * microphone is on (a published, unmuted mic track: LiveKit isMicrophoneEnabled, as Apple #3293 and Android read it).
 * Room music (net/room-nowplaying.js, net/room-music.js): `music` is ours ({ link, title, url } or null), `nowPlaying` the
 * others' ([{ from, link, at }], newest first). -> { leave(), setMuted(on), react(emoji), playMusic(), stopMusic(), state }.
 * A listen-only pass joins muted and setMuted(false) does nothing.
 */
let current = null
export const currentRoom = () => current
const roomListeners = new Set()
// Emoji reactions from the room (voice room plan §5): { id, from, emoji, custom?, at, mine } to each listener, nothing
// kept. `id` is fresh for each one: LiveKit delivers each reliable packet once.
const reactionListeners = new Set()
/** The room screen: each reaction someone in the room sends, and your own as you send it. -> unsubscribe. */
export function onRoomReaction(cb) { reactionListeners.add(cb); return () => reactionListeners.delete(cb) }
const tellReaction = r => { for (const cb of [...reactionListeners]) try { cb(r) } catch {} }
const reactionId = () => globalThis.crypto?.randomUUID?.() ?? `${Date.now()}-${Math.random()}`
/** Screens: the live room's state (or null) after every change, in any group. -> unsubscribe. */
export function onVoiceRoom(cb) { roomListeners.add(cb); return () => roomListeners.delete(cb) }
/** The room this page is in now: its state, or null. */
export const voiceRoomState = () => (current ? current.state : null)
const tell = () => { for (const cb of [...roomListeners]) try { cb(voiceRoomState()) } catch {} }
/** Leaves the room when it is `ref`'s (leaving the group itself: its room goes with it). Closing the group's chat no
 *  longer leaves: the room stays live behind the app-wide mini bar (components/GroupVoiceMiniBar.jsx, Apple #3288). */
export async function leaveVoiceRoomOf(ref) {
  if (current && current.state.ref && groupKey(current.state.ref) === groupKey(ref)) await current.leave()
}
/** Leaves the room unless it was joined as `account`: another account signed in (or none) must not stay in a room
 *  the last one joined, since the room is joined as the person. */
export async function leaveVoiceRoomUnlessAccount(account) {
  if (current && current.state.account !== account) await current.leave()
}

/** `name`: the group's name, for the mini bar once the chat is closed. `account`: who joined (the signed-in pubkey). */
export async function joinVoiceRoom({ livekit, creds, ref, name = "", account = "", onChange = () => {} }) {
  if (current) await current.leave()
  const { Room, RoomEvent, Track } = livekit
  // Muting stops the microphone track (the browser's mic light goes off), not just its sending.
  const room = new Room({ adaptiveStream: false, dynacast: false, audioCaptureDefaults: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }, publishDefaults: { stopMicTrackOnMute: true } })
  const audioEls = new Map() // track sid -> <audio>
  const state = { phase: "connecting", reason: "", muted: true, canPublish: !!creds.canPublish, speakers: [], here: [], micOn: [], music: null, nowPlaying: [], silent: false, ref, name: String(name ?? ""), account: account ?? "" }
  const me = pubkeyFromIdentity(creds.identity)
  const emit = () => { try { onChange({ ...state }) } catch {} tell() }
  const people = () => {
    const out = []
    if (me) out.push(me)
    for (const p of room.remoteParticipants?.values?.() ?? []) { const pk = pubkeyFromIdentity(p.identity); if (pk && !out.includes(pk)) out.push(pk) }
    state.here = out
    mics()
  }
  // Someone else's microphone going off or on moves the muted mark on their tile (Apple #3293). Ours is `muted`.
  const mics = () => {
    const on = []
    for (const p of room.remoteParticipants?.values?.() ?? []) { const pk = pubkeyFromIdentity(p.identity); if (pk && pk !== me && p.isMicrophoneEnabled && !on.includes(pk)) on.push(pk) }
    state.micOn = on
  }
  const micChanged = () => { mics(); emit() }
  // Room music: our song mixed into the microphone, and what each other person says they are playing.
  let music = null
  const sendNowPlaying = async (link, to = null) => {
    const bytes = encodeNowPlaying(link)
    if (!bytes) return
    try { await room.localParticipant.publishData(bytes, { reliable: true, topic: NOWPLAYING_TOPIC, ...(to ? { destinationIdentities: [to] } : {}) }) } catch {}
  }
  const endMusic = async () => {
    const m = music, had = state.music
    if (!m) return
    music = null
    await m.stop()
    state.music = null
    if (had?.link) await sendNowPlaying("")
    emit()
  }
  // Joining waits for the signer and the server, and by then the browser (every iPhone's, Safari's) may count the tap on
  // Join as over and refuse to play anything: the room is silent till a new tap. Any tap does; the room also says so.
  const hear = async () => { try { await room.startAudio?.() } catch {} }
  const tap = () => { hear() }
  const setSilent = on => {
    if (state.phase === "left") on = false
    if (state.silent === on) return
    state.silent = on
    for (const type of ["click", "keydown"]) globalThis.document?.[on ? "addEventListener" : "removeEventListener"]?.(type, tap, true)
    emit()
  }
  const handle = {
    get state() { return { ...state } },
    room,
    async setMuted(on) {
      if (!state.canPublish || state.phase !== "live") { state.muted = true; emit(); return }
      // While music plays the published track stays on (it carries the song): only the voice in the mix goes.
      if (music) {
        try { await music.setMicOn(!on); state.muted = !!on; state.reason = "" }
        catch (e) { state.muted = true; state.reason = micReason(e) }
        emit(); return
      }
      try { await room.localParticipant.setMicrophoneEnabled(!on); state.muted = !!on; state.reason = "" }
      catch (e) { state.muted = true; state.reason = micReason(e) }
      emit()
    },
    /** Sends a reaction to the people in the room now (one reliable LiveKit data message on nostr.reaction, nothing
     *  stored), and
     *  shows it here at once. `custom`: a NIP-30 emoji { shortcode, url }, sent as its picture's URL alone. A listen-only pass
     *  can't send data (pyramid sets canPublishData false), so it sends nothing. -> sent */
    async react(emoji, custom = null) {
      const bytes = encodeRoomReaction(emoji, { custom })
      if (!bytes || !state.canPublish || state.phase !== "live" || !me) return false
      const sent = decodeRoomReaction(bytes, REACTION_TOPIC)
      tellReaction({ id: reactionId(), from: me, emoji: sent.emoji, ...(sent.custom ? { custom: sent.custom } : {}), at: Date.now(), mine: true })
      try { await room.localParticipant.publishData(bytes, { reliable: true, topic: REACTION_TOPIC }); return true } catch { return false }
    },
    /** Plays `url` into the room as our voice, mic left as it is; tells the room `link` (a song naddr or https URL,
     *  "" for none) on nv.nowplaying. Not while someone else's now-playing is live (one at a time), not on a listen-only
     *  pass. -> null, or why not (a sentence). */
    async playMusic({ url, link = "", title = "" }) {
      if (!state.canPublish || state.phase !== "live" || !me) return "You can't play music in this room."
      if (state.nowPlaying.length) return "Someone else is playing music. Wait for them to stop."
      if (music) await endMusic()
      const m = roomMusic({ room, Track, onEnd: () => { if (music === m) endMusic() } })
      try { await m.start(url, { micOn: !state.muted }) } catch { return "That song didn't load. Try another." }
      if (state.phase !== "live") { m.dispose(); return null }
      music = m
      state.music = { link: link || "", title: String(title ?? ""), url: String(url ?? "") }
      emit()
      if (link) await sendNowPlaying(link)
      return null
    },
    /** Plays the room's sound, from a tap: for when `state.silent` (the browser refused to start it by itself). */
    hear,
    /** Stops our song; the room hears an empty now-playing. */
    stopMusic: () => endMusic(),
    async leave() {
      if (current === handle) current = null
      if (state.phase === "left") return
      state.phase = "left"
      setSilent(false)
      if (music) { music.dispose(); music = null; state.music = null }
      holdPlayerForRoom(false)
      for (const el of audioEls.values()) { try { el.remove() } catch {} }
      audioEls.clear()
      try { await room.disconnect() } catch {}
      emit()
    },
  }
  current = handle
  // Audio only: nothing is subscribed by itself; each audio track is asked for, a video one never is.
  const takeAudio = pub => { if (pub?.kind === Track.Kind.Audio && !pub.isSubscribed) { try { pub.setSubscribed(true) } catch {} } }
  room
    .on(RoomEvent.TrackPublished, pub => { takeAudio(pub); micChanged() })
    .on(RoomEvent.TrackUnpublished, micChanged)
    .on(RoomEvent.TrackMuted, micChanged)
    .on(RoomEvent.TrackUnmuted, micChanged)
    .on(RoomEvent.TrackSubscribed, (track, pub) => {
      if (track.kind !== Track.Kind.Audio) return // audio only: a video track someone else sends is never shown
      const el = track.attach()
      el.dataset.nvVoice = "1"
      globalThis.document?.body?.appendChild(el)
      audioEls.set(pub.trackSid, el)
    })
    .on(RoomEvent.AudioPlaybackStatusChanged, () => setSilent(room.canPlaybackAudio === false))
    .on(RoomEvent.TrackUnsubscribed, (track, pub) => { const el = audioEls.get(pub.trackSid); if (el) { track.detach(el); el.remove(); audioEls.delete(pub.trackSid) } })
    // A newcomer hears what we are playing (data messages aren't kept for late joiners); someone leaving takes theirs.
    .on(RoomEvent.ParticipantConnected, p => { people(); emit(); if (state.music?.link && p?.identity) sendNowPlaying(state.music.link, p.identity) })
    .on(RoomEvent.ParticipantDisconnected, () => { people(); state.nowPlaying = keepPresent(state.nowPlaying, state.here); emit() })
    .on(RoomEvent.ActiveSpeakersChanged, list => { state.speakers = list.map(p => pubkeyFromIdentity(p.identity)).filter(Boolean); emit() })
    // Reactions (NIP-29 AV reactions, nips#2583): one data message on nostr.reaction. The sender is the packet's
    // LiveKit identity (pyramid-signed token) as a pubkey; livekit-client passes no participant while it doesn't know
    // the sender yet, and then the reaction is dropped.
    .on(RoomEvent.DataReceived, (payload, participant, _kind, topic) => {
      if (topic === NOWPLAYING_TOPIC) {
        const from = pubkeyFromIdentity(participant?.identity)
        const got = decodeNowPlaying(payload, topic)
        if (!got || !from || from === me) return
        state.nowPlaying = withNowPlaying(state.nowPlaying, from, got.link)
        return emit()
      }
      if (topic !== REACTION_TOPIC || !participant?.identity) return
      const from = pubkeyFromIdentity(participant.identity)
      const got = decodeRoomReaction(payload, topic)
      if (!got || !from || from === me) return
      tellReaction({ id: reactionId(), from, emoji: got.emoji, ...(got.custom ? { custom: got.custom } : {}), at: Date.now(), mine: false })
    })
    .on(RoomEvent.Disconnected, () => {
      if (state.phase === "left") return
      state.phase = "left"; if (current === handle) current = null
      setSilent(false)
      if (music) { music.dispose(); music = null; state.music = null }
      holdPlayerForRoom(false)
      emit()
    })
  emit()
  try {
    await room.connect(creds.serverUrl, creds.token, { autoSubscribe: false })
  } catch (e) {
    if (current === handle) current = null
    state.phase = "failed"; state.reason = "Couldn't connect to the voice room."
    emit()
    return handle
  }
  if (state.phase === "left") { try { await room.disconnect() } catch {} return handle }
  state.phase = "live"
  holdPlayerForRoom(true) // the Music player waits until the room is left (readers/player-guard.js)
  for (const p of room.remoteParticipants?.values?.() ?? []) for (const pub of p.trackPublications?.values?.() ?? []) takeAudio(pub)
  people()
  // Everyone joins muted (Logen 1ec19747; Apple GroupVoiceSession.connected): walking in never puts your voice in the
  // room. The microphone, and the browser's permission prompt, wait for the first Unmute (setMuted).
  emit()
  return handle
}

const micReason = e => /NotAllowed|Permission/i.test(String(e?.name ?? e?.message ?? e))
  ? "The browser didn't allow the microphone. You can listen."
  : "No microphone. You can listen."
