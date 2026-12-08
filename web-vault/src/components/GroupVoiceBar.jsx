// A group chat's voice room, at its top (group audio G5): Join or Open in the header beside Info, and who is in it in the
// presence strip under the header, beside "Active recently" (Logen 629af962 moved Join out of the old bar; Apple
// GroupVoiceJoinButton.swift + GroupPresenceStrip.swift). Shown only when the relay's own 39000 says the group has a
// room (net/groups.js keeps `voice` and `voiceHere` from the relay's key alone); faces from the relay's 39004.
// Someone outside your web gets the group's picture in the strip, as in the room (voiceFaceShown; Apple #3307).
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
import { GroupDisc } from "./GroupVoiceMiniBar.jsx"
import { voiceFaceShown } from "../net/voice-minimise.js"
import { onVoiceRoom, voiceRoomState } from "../net/groups-voice.js"
import { groupKey } from "../net/group-ref.js"

/** The live room's state, re-read on every change. */
export function useVoiceRoom() {
  const [st, set] = useState(voiceRoomState)
  useEffect(() => onVoiceRoom(set), [])
  return st
}

const MAX_FACES = 5

/** What the bar says: null for no bar; else { label, faces, more, inRoom }. Pure, for tests. */
export function voiceBarLine(st, ref, room) {
  if (!st?.voice?.hasRoom) return null
  const inRoom = !!room && room.phase !== "left" && room.phase !== "failed" && groupKey(room.ref) === groupKey(ref)
  const here = inRoom ? room.here : (st.voiceHere ?? [])
  const n = here.length
  const label = inRoom ? (n > 1 ? `You're in the voice room with ${n - 1} ${n - 1 === 1 ? "other" : "others"}` : "You're in the voice room")
    : n ? `${n} in the voice room`
    // No 39004 yet is not an empty room: pyramid on LiveKit Cloud never publishes one (G6 check with Flotilla, 12-03),
    // so a room with people in it would read "nobody in it". Only a relay-signed empty 39004 says that.
    : Array.isArray(st.voiceHere) ? "Voice room, nobody in it" : "Voice room"
  return { label, faces: here.slice(0, MAX_FACES), more: Math.max(0, n - MAX_FACES), inRoom }
}

/** In the room's faces: who the strip shows "In voice" (the live room's list once this page is in it, else the 39004). */
export function inVoice(st, ref, room) {
  const line = voiceBarLine(st, ref, room)
  return line ? (line.inRoom ? room.here : (st.voiceHere ?? [])) : []
}

/** The voice room's button at the top right of a group chat, beside Info (Logen 629af962; it replaced the Join bar):
 *  Join when the group has a room and this page isn't in it (opening the room joins it, GroupVoiceRoom.jsx), Open once
 *  it is. Nothing when the relay's 39000 has no room. Apple twin Views/Groups/GroupVoiceJoinButton.swift. */
export function GroupVoiceJoin({ st, groupRef: ref, onOpen, canSign = true }) {
  const room = useVoiceRoom()
  const line = voiceBarLine(st, ref, room)
  if (!line) return null
  return line.inRoom
    ? <button type="button" class="small group-voice-join live" aria-label="Open the voice room" title={line.label} onClick={onOpen}><Headphones />Open</button>
    : <button type="button" class="primary small group-voice-join" aria-label="Join the voice room" title={line.label} disabled={!canSign} onClick={onOpen}><Headphones />Join</button>
}

const Headphones = () => (
  <svg class="group-voice-icon" viewBox="0 0 24 24" width="14" height="14" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
    <path d="M3 18v-6a9 9 0 0 1 18 0v6" /><path d="M21 19a2 2 0 0 1-2 2h-1v-6h3zM3 19a2 2 0 0 0 2 2h1v-6H3z" />
  </svg>
)

const MAX_STRIP_FACES = 4

/** The strip's faces, at most MAX_STRIP_FACES: `face` true draws the person's own picture, false the group's. The voice
 *  room's rule (voiceFaceShown, `trust` its inputs): you, or someone inside your web who isn't blocked, once the block
 *  list has loaded. No `trust`, nobody's picture, so a stranger's picture host never learns your IP from this header.
 *  Pure, for tests. Apple twin GroupPresenceStrip.swift face(_:). */
export function stripFaces(people, trust = null) {
  return people.slice(0, MAX_STRIP_FACES).map(pk => ({ pubkey: pk, face: !!trust && voiceFaceShown(pk, trust) }))
}

function Faces({ people, trust, name, picture }) {
  return (
    <span class="group-voice-faces" aria-hidden="true">
      {stripFaces(people, trust).map(({ pubkey: pk, face }) => <span key={pk} class="group-voice-face">{face
        ? <Avatar pubkey={pk} size={22} liveTap={false} />
        : <GroupDisc name={name} picture={picture} size={22} />}</span>)}
      {people.length > MAX_STRIP_FACES && <span class="group-voice-more small">+{people.length - MAX_STRIP_FACES}</span>}
    </span>
  )
}

/** Who is around, in one slim row under the group's header: "In voice" (tap opens the room) and "Active recently"
 *  (posted in the last 10 minutes, net/group-activity.js). Nothing when both are empty. `trust`: voiceFaceShown's inputs
 *  (stripFaces). Apple GroupPresenceStrip.swift. */
export function GroupPresenceStrip({ st, groupRef: ref, active, onOpen, trust = null, name = "", nameOf = pk => pk.slice(0, 8) }) {
  const room = useVoiceRoom()
  const voice = inVoice(st, ref, room)
  if (!voice.length && !active.length) return null
  const said = people => people.slice(0, MAX_STRIP_FACES).map(nameOf).join(", ") + (people.length > MAX_STRIP_FACES ? ` and ${people.length - MAX_STRIP_FACES} more` : "")
  return (
    <div class="group-presence" role="region" aria-label="Who is around">
      {voice.length > 0 && (
        <button type="button" class="group-presence-part voice" aria-label={`In voice: ${said(voice)}. Open the voice room`} onClick={onOpen}>
          <Headphones /><span class="group-presence-title">In voice</span><Faces people={voice} trust={trust} name={name} picture={st?.info?.picture ?? ""} />
        </button>
      )}
      {active.length > 0 && (
        <span class="group-presence-part active" role="group" aria-label={`Active recently: ${said(active)}`}>
          <span class="group-presence-dot" aria-hidden="true" /><span class="group-presence-title">Active recently</span><Faces people={active} trust={trust} name={name} picture={st?.info?.picture ?? ""} />
        </span>
      )}
    </div>
  )
}
