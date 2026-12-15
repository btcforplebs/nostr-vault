// Emoji reactions inside a group voice room (voice room plan §5): a LiveKit data message to the people in the room
// now, nothing stored, through the same LiveKit server that already carries the audio. Pure, for tests;
// net/groups-voice.js sends and receives.
//
// The wire (NIP-29 "Reactions in AV spaces", nostr-protocol/nips#2583; no JSON, per fiatjaf and Logen, Tod 73b144c7):
// - Sent as one reliable data message (livekit-client publishData) to the whole room on topic "nostr.reaction", at
//   most 4096 bytes. The payload is plain UTF-8 text, nothing else: either one unicode emoji ("🔥"), or one https URL
//   (≤1024 characters) of a custom emoji's picture. No JSON, no `t`, no shortcode. No nonce: LiveKit delivers each
//   reliable packet once, and nothing is ever sent again.
// - Not a text stream: any participant could tie up receivers with a stream that never ends (staab, nips#2583).
// - Read: data messages on "nostr.reaction" only. A payload starting with https:// is a custom emoji picture;
//   anything else must be exactly one emoji, or it is dropped (old JSON packets too).
// - The sender is the packet's participant identity's first 64 characters (its pubkey), never the payload. A message
//   with no participant or identity (livekit-client doesn't know the sender yet) is dropped.
import { oneEmoji } from "./reaction-burst.js"

export const REACTION_TOPIC = "nostr.reaction"
/** The cap on one reaction packet. */
export const MAX_REACTION_BYTES = 4096
/** The cap on a custom emoji's URL. */
export const MAX_URL_CHARS = 1024

/** A custom emoji picture's URL as the wire carries it: https, a host, no spaces or control characters, ≤1024, else "". */
export function cleanEmojiUrl(s) {
  if (typeof s !== "string" || s.length > MAX_URL_CHARS || !/^https:\/\/[^\s\u0000-\u001f\u007f]+$/.test(s)) return ""
  let u
  try { u = new URL(s) } catch { return "" }
  return u.protocol === "https:" && u.hostname ? s : ""
}

/** The bytes a reaction goes out as, or null: the emoji itself, or for a custom emoji (`custom`, anything with a
 *  `url`, such as NIP-30's { shortcode, url }) its picture's URL. */
export function encodeRoomReaction(emoji, { custom = null } = {}) {
  const text = custom ? cleanEmojiUrl(custom?.url) : oneEmoji(emoji) === emoji ? emoji : ""
  if (!text) return null
  const bytes = new TextEncoder().encode(text)
  return bytes.length <= MAX_REACTION_BYTES ? bytes : null
}

/** A received packet as { emoji } or, for a custom emoji, { emoji: <url>, custom: { url } }; null for another topic
 *  (Flotilla's chat, the old nv.reaction and others), over 4096 bytes, not UTF-8, an https:// payload that is not one
 *  clean URL, or anything else that is not exactly one emoji (old JSON packets included). */
export function decodeRoomReaction(payload, topic) {
  if (topic !== REACTION_TOPIC || !payload || !(payload.length <= MAX_REACTION_BYTES)) return null
  let text
  try { text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(payload) } catch { return null }
  if (text.startsWith("https://")) { const url = cleanEmojiUrl(text); return url ? { emoji: url, custom: { url } } : null }
  return text && oneEmoji(text) === text ? { emoji: text } : null
}
