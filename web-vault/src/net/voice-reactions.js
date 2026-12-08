// Emoji reactions inside a group voice room (voice room plan §5): a LiveKit data message to the people in the room
// now, nothing stored, through the same LiveKit server that already carries the audio. The contract (topic, payload,
// size) is written in net/reaction-burst.js. Pure, for tests; net/groups-voice.js sends and receives.
import { oneEmoji } from "./reaction-burst.js"

export const REACTION_TOPIC = "nv.reaction"
export const MAX_REACTION_BYTES = 64

/** The bytes a reaction goes out as, or null for anything that isn't one emoji. */
export function encodeRoomReaction(emoji) {
  const e = oneEmoji(emoji)
  if (!e) return null
  const bytes = new TextEncoder().encode(JSON.stringify({ e }))
  return bytes.length <= MAX_REACTION_BYTES ? bytes : null
}

/** A received packet's emoji, or null: another topic (Flotilla and others ignore ours, and we theirs), over 64 bytes,
 *  not JSON, or not exactly one emoji. */
export function decodeRoomReaction(payload, topic) {
  if (topic !== REACTION_TOPIC || !payload || payload.length > MAX_REACTION_BYTES) return null
  try { return oneEmoji(JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(payload))?.e) || null } catch { return null }
}
