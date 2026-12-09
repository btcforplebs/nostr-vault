// A group voice room that outlives its chat (web twin of Apple #3288, voice minimise): closing the chat keeps the room
// live, and an app-wide mini bar (components/GroupVoiceMiniBar.jsx) carries its mic, Back to room and Leave. The pure
// parts are here, for tests. Apple: Views/Components/CollapsedVoiceRoomButton.swift + GroupVoiceSession.collapsed*.
import { groupHost, groupKey } from "./group-ref.js"
import { insideWeb } from "./web-trust.js"

/** What the mini bar shows: null for no bar (no room, it ended, or its own chat is the screen); else
 *  { key, name, connecting, mic } where mic is "mute" (talking), "unmute" (muted) or null (listen-only or joining). */
export function miniBarLine(room, onScreenKey = null) {
  if (!room?.ref || (room.phase !== "live" && room.phase !== "connecting")) return null
  const key = groupKey(room.ref)
  if (onScreenKey && onScreenKey === key) return null
  const connecting = room.phase === "connecting"
  const mic = connecting || !room.canPublish ? null : room.muted ? "unmute" : "mute"
  return { key, name: room.name || groupHost(room.ref), connecting, mic, count: Math.max(1, new Set(room.here ?? []).size) }
}

/** The mini bar's second line when nobody is talking (Apple GroupVoiceInRoomBar.status): "Joining voice room…",
 *  "Listening" for a listen-only pass, else "Muted · N in the room" / "Mic on · N in the room" (you count). */
export function miniBarStatus(line) {
  if (!line) return ""
  if (line.connecting) return "Joining voice room…"
  if (!line.mic) return "Listening"
  return `${line.mic === "unmute" ? "Muted" : "Mic on"} · ${line.count ?? 1} in the room`
}

/** The folded tab bar's voice circle (Apple CollapsedVoiceRoomButton + GroupVoiceSession.collapsedTap): null when not
 *  in a room; a tap mutes and unmutes ("mute"), or opens the room for a listen-only pass or a join still connecting
 *  ("open"). Unlike the mini bar it shows on the room's own chat too. `label` is its spoken name. */
export function foldedVoice(room) {
  if (!room?.ref || (room.phase !== "live" && room.phase !== "connecting")) return null
  const canMute = room.phase === "live" && !!room.canPublish
  const tap = canMute ? "mute" : "open"
  return { key: groupKey(room.ref), name: room.name || groupHost(room.ref), tap, connecting: room.phase === "connecting",
    muted: canMute && !!room.muted, listen: room.phase === "live" && !room.canPublish,
    label: tap === "mute" ? (room.muted ? "Unmute" : "Mute") : "Open the voice room" }
}

/** The group's chat address on a phone; the desktop layout moves it beside Messages (desktop/routes.js deskRedirect). */
export const roomChatHash = ref => `#/group/${encodeURIComponent(groupKey(ref))}`

// Back to room: the chat it opens shows the room at once, not the messages. One ask, taken once by that group's chat.
let openAsked = null
export function askRoomOpen(key) { openAsked = key }
/** GroupChatScreen on mount: whether Back to room brought you (and forget the ask either way, so it can't go stale). */
export function takeRoomOpen(key) { const yes = !!key && openAsked === key; openAsked = null; return yes }

// ---- Who the mini circle shows (voice room plan §6, Logen go c6cc3969) ----
// The face of whoever is talking, the group's picture when nobody is, with no flicker on quick swaps. Web goes first;
// Apple (GroupVoiceSpeakerPick.swift) and Android (GroupVoiceSpeakerPick.kt) copy these rules and these numbers.
/** dwellMs: a new face stays at least this long. handoverMs: the shown person must be quiet this long before someone
 *  else who is talking takes over (LiveKit's flag drops on breaths). holdMs: nobody talking keeps the last face this
 *  long, then the group picture. fadeMs: the crossfade between pictures (group-voice.css). */
export const SPEAKER = Object.freeze({ dwellMs: 1500, handoverMs: 600, holdMs: 2000, fadeMs: 200 })

/**
 * Who the mini circle shows. Pure. `speakers`: pubkeys talking, loudest first (LiveKit's ActiveSpeakersChanged order).
 * `here`: who is in the room. `me`: never shown (your own face there reads like a mirror; you talking alone gives the
 * group picture). `last`: the previous result, or null. -> { shown: pubkey | null (the group picture), since,
 * quietSince, wakeIn: ms until this answer can change with nothing new arriving, or null }.
 * Rules: sticky (the shown person stays while they talk, even if someone louder starts); a 1.5 s minimum dwell; a
 * 0.6 s quiet hand-over; a 2 s hold before the group picture; someone who left the room is dropped at once.
 */
export function speakerPick({ speakers = [], here = [], me = null, now = Date.now(), last = null } = {}) {
  const inRoom = new Set(here)
  const talking = speakers.filter(pk => pk && pk !== me && inRoom.has(pk))
  const fresh = pk => pk ? { shown: pk, since: now, quietSince: null, wakeIn: null } : { shown: null, since: now, quietSince: null, wakeIn: null }
  const cur = last?.shown
  if (!cur || !inRoom.has(cur) || cur === me) return fresh(talking[0] ?? null)
  if (talking.includes(cur)) return { shown: cur, since: last.since, quietSince: null, wakeIn: null }
  const quietSince = last.quietSince ?? now
  const wait = talking.length ? SPEAKER.handoverMs : SPEAKER.holdMs
  const at = Math.max(quietSince + wait, last.since + SPEAKER.dwellMs)
  if (now >= at) return fresh(talking[0] ?? null)
  return { shown: cur, since: last.since, quietSince, wakeIn: at - now }
}

/**
 * Whether a person's own picture may be drawn in the room (the mini circle and the room grid). The group chat fold's
 * rule (net/group-web-fold.js): you, or someone inside your web (web-trust.js insideWeb, the useDmTrust set) who isn't
 * blocked, once the block list has loaded. Anyone else gets the group's picture, so a stranger's picture host never
 * learns your IP because they spoke. Pure.
 */
export function voiceFaceShown(pk, { me = null, follows = [], trusted = null, blocked = null, blocksLoaded = true } = {}) {
  if (!pk) return false
  if (pk === me) return true
  if (!blocksLoaded || blocked?.has?.(pk)) return false
  return insideWeb(pk, trusted, { me, follows })
}

// ---- Who is talking, by name and face (Logen 1ec19747) ----
// The mini bar and the room's header show up to 3 talkers' faces and "Alice is talking". Built on speakerPick: its face
// leads, so the circle and the line agree; everyone else who talked stays listed for SPEAKER.holdMs after their last
// word (LiveKit's flag drops on breaths). Apple twin: Models/Groups/GroupVoiceTalkers.swift (same rules, same cases).
export const MAX_TALKER_FACES = 3

/**
 * Pure. Same inputs as speakerPick. `last`: the previous result, or null. -> { pick (speakerPick's result), heard:
 * { pubkey: last ms heard }, order: [pubkey] (who started first), talkers: [pubkey] (lead first, then order), wakeIn:
 * ms until this can change with nothing new arriving, or null }. You are never listed; anyone who left is dropped.
 */
export function talkersPick({ speakers = [], here = [], me = null, now = Date.now(), last = null } = {}) {
  const pick = speakerPick({ speakers, here, me, now, last: last?.pick ?? null })
  const inRoom = new Set(here)
  const heard = { ...(last?.heard ?? {}) }
  const order = [...(last?.order ?? [])]
  for (const pk of speakers) {
    if (!pk || pk === me || !inRoom.has(pk)) continue
    heard[pk] = now
    if (!order.includes(pk)) order.push(pk)
  }
  for (const pk of Object.keys(heard)) if (!inRoom.has(pk) || now - heard[pk] >= SPEAKER.holdMs) delete heard[pk]
  const kept = order.filter(pk => pk in heard)
  const lead = pick.shown
  const talkers = lead ? [lead, ...kept.filter(pk => pk !== lead)] : kept
  const waits = Object.values(heard).map(at => at + SPEAKER.holdMs - now)
  if (pick.wakeIn != null) waits.push(pick.wakeIn)
  return { pick, heard, order: kept, talkers, wakeIn: waits.length ? Math.max(0, Math.min(...waits)) : null }
}

/** The faces to draw: talkers whose own picture may be shown (`shows`, voiceFaceShown), at most MAX_TALKER_FACES. */
export const talkerFaces = (talkers, shows) => talkers.filter(shows).slice(0, MAX_TALKER_FACES)

/** "Alice is talking" / "Alice and Bob are talking" / "Alice, Bob and Dan are talking" / "Alice, Bob and 2 others are
 *  talking"; `short` (the narrow mini bar): 3 or more read "Alice and 2 others are talking". null for nobody. */
export function talkingLine(names, { short = false } = {}) {
  const n = names.length
  if (!n) return null
  if (short && n >= 3) return `${names[0]} and ${n - 1} others are talking`
  if (n === 1) return `${names[0]} is talking`
  if (n === 2) return `${names[0]} and ${names[1]} are talking`
  if (n === 3) return `${names[0]}, ${names[1]} and ${names[2]} are talking`
  return `${names[0]}, ${names[1]} and ${n - 2} others are talking`
}
