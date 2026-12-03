// The voice room's bar at the top of a group chat (group audio G5; Apple Views/Groups/GroupVoiceBar.swift, G3): shown
// only when the relay's own 39000 says the group has a room (net/groups.js keeps `voice` and `voiceHere` from the
// relay's key alone), with the faces of who is in it from the relay's 39004, and Join, or Open when this page is in it.
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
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

export function GroupVoiceBar({ st, groupRef: ref, onOpen, load = () => true }) {
  const room = useVoiceRoom()
  const line = voiceBarLine(st, ref, room)
  if (!line) return null
  return (
    <div class={`group-voice-bar${line.inRoom ? " live" : ""}`} role="region" aria-label="Voice room">
      <span class="group-voice-faces" aria-hidden="true">
        {line.faces.map(pk => <span key={pk} class="group-voice-face"><Avatar pubkey={pk} size={24} load={load(pk)} liveTap={false} /></span>)}
        {line.more > 0 && <span class="group-voice-more small">+{line.more}</span>}
      </span>
      <span class="group-voice-label small">{line.label}</span>
      <button type="button" class={line.inRoom ? "small" : "primary small"} onClick={onOpen}>{line.inRoom ? "Open" : "Join"}</button>
    </div>
  )
}
