// A group voice room that outlives its chat (web twin of Apple #3288, voice minimise): closing the chat keeps the room
// live, and an app-wide mini bar (components/GroupVoiceMiniBar.jsx) carries its mic, Back to room and Leave. The pure
// parts are here, for tests. Apple: Views/Components/CollapsedVoiceRoomButton.swift + GroupVoiceSession.collapsed*.
import { groupHost, groupKey } from "./group-ref.js"

/** What the mini bar shows: null for no bar (no room, it ended, or its own chat is the screen); else
 *  { key, name, connecting, mic } where mic is "mute" (talking), "unmute" (muted) or null (listen-only or joining). */
export function miniBarLine(room, onScreenKey = null) {
  if (!room?.ref || (room.phase !== "live" && room.phase !== "connecting")) return null
  const key = groupKey(room.ref)
  if (onScreenKey && onScreenKey === key) return null
  const connecting = room.phase === "connecting"
  const mic = connecting || !room.canPublish ? null : room.muted ? "unmute" : "mute"
  return { key, name: room.name || groupHost(room.ref), connecting, mic }
}

/** The group's chat address on a phone; the desktop layout moves it beside Messages (desktop/routes.js deskRedirect). */
export const roomChatHash = ref => `#/group/${encodeURIComponent(groupKey(ref))}`

// Back to room: the chat it opens shows the room at once, not the messages. One ask, taken once by that group's chat.
let openAsked = null
export function askRoomOpen(key) { openAsked = key }
/** GroupChatScreen on mount: whether Back to room brought you (and forget the ask either way, so it can't go stale). */
export function takeRoomOpen(key) { const yes = !!key && openAsked === key; openAsked = null; return yes }
