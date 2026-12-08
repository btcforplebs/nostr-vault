// The voice room's mini bar (web twin of Apple #3288's folded-bar room button): while this page is in a group's voice
// room and that group's chat isn't the screen, a slim bar floats above the tab bar with the group's name, the mic
// (Mute / Unmute; nothing for a listen-only pass), Back to room (opens the chat with the room showing) and Leave.
// Mounted once, app-wide (main.jsx). The room is joined as the person, so it leaves when another account signs in or
// the app signs out (this bar unmounts with the signed-in app). Pure parts: net/voice-minimise.js.
import { useEffect, useState } from "preact/hooks"
import { currentRoom, leaveVoiceRoomUnlessAccount, onVoiceRoom, voiceRoomState } from "../net/groups-voice.js"
import { askRoomOpen, miniBarLine, roomChatHash } from "../net/voice-minimise.js"
import { groupOnScreen } from "../net/group-notify.js"

// GroupVoiceBar.jsx has the same hook; this bar is in the boot bundle, so it doesn't pull that file (and Avatar) in.
function useVoiceRoom() {
  const [st, set] = useState(voiceRoomState)
  useEffect(() => onVoiceRoom(set), [])
  return st
}

function useOnScreenGroup() {
  const [key, setKey] = useState(() => groupOnScreen())
  useEffect(() => {
    const read = () => setKey(groupOnScreen())
    addEventListener("hashchange", read); document.addEventListener("visibilitychange", read)
    return () => { removeEventListener("hashchange", read); document.removeEventListener("visibilitychange", read) }
  }, [])
  return key
}

export function GroupVoiceMiniBar({ account }) {
  const room = useVoiceRoom()
  const onScreen = useOnScreenGroup()
  // Another account, or signing out (unmount): the room the last one joined is left.
  useEffect(() => { leaveVoiceRoomUnlessAccount(account); return () => { leaveVoiceRoomUnlessAccount(null) } }, [account])
  const line = miniBarLine(room, onScreen)
  if (!line) return null
  const back = () => { askRoomOpen(line.key); location.hash = roomChatHash(room.ref) }
  return (
    <div class="group-voice-mini" role="region" aria-label={`Voice room of ${line.name}`}>
      <button type="button" class="group-voice-mini-open" onClick={back} aria-label={`Back to the voice room of ${line.name}`}>
        <span class="group-voice-mini-dot" aria-hidden="true" />
        <span class="group-voice-mini-text">
          <span class="group-voice-mini-name">{line.name}</span>
          <span class="muted small">{line.connecting ? "Joining…" : line.mic ? "Voice room" : "Listening"}</span>
        </span>
      </button>
      {line.mic && <button type="button" class={line.mic === "unmute" ? "small primary" : "small"} aria-pressed={line.mic === "unmute"}
        onClick={() => currentRoom()?.setMuted(line.mic === "mute")}>{line.mic === "mute" ? "Mute" : "Unmute"}</button>}
      <button type="button" class="small danger" onClick={() => currentRoom()?.leave()}>Leave</button>
    </div>
  )
}
