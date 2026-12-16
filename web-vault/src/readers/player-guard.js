// The Music player never plays over a voice room (room music, RESEARCH/NV_ROOM_MUSIC_2026_12_16.md; Apple
// MusicPlayerService.startPlayback refuses while AudioSessionManager.callIsActive). While this page is live in a room,
// a song started anywhere (a song card in the room's "now playing" row, the Music tab) loads paused, and Play says
// why. net/groups-voice.js turns the hold on when a room goes live and off when it ends; readers/player.js reads it.
// Its own file so the player and the room don't import each other.
export const ROOM_HOLD_TEXT = "Plays after you leave the room."

let held = false
const listeners = new Set()

/** Whether a live voice room holds the player paused. */
export const roomHoldsPlayer = () => held

/** The room going live (true) or ending (false). Going live pauses whatever the player is playing. */
export function holdPlayerForRoom(on) {
  const was = held
  held = !!on
  if (held !== was) for (const cb of [...listeners]) try { cb(held) } catch {}
}

/** The player: hears the hold change. -> unsubscribe */
export function onRoomHold(cb) { listeners.add(cb); return () => listeners.delete(cb) }
