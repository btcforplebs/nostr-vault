// Emoji reactions inside a group voice room (voice room plan §5): a LiveKit text stream to the people in the room now,
// nothing stored, through the same LiveKit server that already carries the audio. Pure, for tests;
// net/groups-voice.js sends and receives.
//
// The wire (NIP-29 "Reactions in AV spaces", nostr-protocol/nips#2583 with staab's rules, Logen go c3730bcd):
// - Sent as a text stream (livekit-client sendText) to the whole room on topic "nostr.reaction", at most 4096 bytes:
//   {"t":"react","e":"🔥"}. A NIP-30 custom emoji has e ":<shortcode>:" and custom {shortcode, url (https, ≤1024),
//   set? ("30030:<pubkey>:<d>")}. No nonce: LiveKit delivers each stream once, and nothing is resent.
// - Read: text streams on "nostr.reaction" only (reading stops past 4096 bytes; a stream whose header says more is
//   skipped). LiveKit data messages (the old nv.reaction, edufeed.call and nostr.reaction data) are not read or sent
//   any more (Logen d919bfdb: the old way is dropped).
// - The sender is the LiveKit identity's first 64 characters (its pubkey), never the payload; unknown sender = dropped.
import { oneEmoji } from "./reaction-burst.js"

export const REACTION_TOPIC = "nostr.reaction"
/** The NIP's cap on one reaction's text. */
export const MAX_REACTION_BYTES = 4096

const SHORTCODE = /^[A-Za-z0-9_-]{1,64}$/
const SET_ADDRESS = /^30030:[0-9a-f]{64}:[^\s]{1,256}$/
const byteLength = s => new TextEncoder().encode(s).length

/** A NIP-30 custom emoji, checked as the NIP says: { shortcode, url, set? } or null. */
export function cleanCustom(c) {
  if (!c || typeof c !== "object" || Array.isArray(c)) return null
  const { shortcode, url, set } = c
  if (typeof shortcode !== "string" || !SHORTCODE.test(shortcode)) return null
  if (typeof url !== "string" || url.length > 1024) return null
  let u
  try { u = new URL(url) } catch { return null }
  if (u.protocol !== "https:" || !u.hostname) return null
  if (set !== undefined && (typeof set !== "string" || !SET_ADDRESS.test(set))) return null
  return set === undefined ? { shortcode, url } : { shortcode, url, set }
}

/** The text a reaction goes out as on the stream, or null: one emoji, or a valid custom emoji (`custom`). */
export function encodeRoomReaction(emoji, { custom = null } = {}) {
  let msg
  if (custom) {
    const c = cleanCustom(custom)
    if (!c) return null
    msg = { t: "react", e: `:${c.shortcode}:`, custom: c }
  } else {
    const e = oneEmoji(emoji)
    if (!e) return null
    msg = { t: "react", e }
  }
  const text = JSON.stringify(msg)
  return byteLength(text) <= MAX_REACTION_BYTES ? text : null
}

/** A parsed object as { emoji, custom? }, or null. `t` must be "react"; unknown fields (an old `n`) are ignored. */
function fromObject(o) {
  if (!o || typeof o !== "object" || Array.isArray(o)) return null
  if (o.t !== "react") return null
  if (o.custom !== undefined) {
    const c = cleanCustom(o.custom)
    return c && o.e === `:${c.shortcode}:` ? { emoji: o.e, custom: c } : null
  }
  const e = oneEmoji(o.e)
  return e ? { emoji: e } : null
}

/** A received stream's text as { emoji, custom? }, or null: over 4096 bytes, not JSON, `t` other than "react", not
 *  exactly one emoji, or a custom emoji that breaks the NIP's rules. */
export function decodeRoomText(text) {
  if (typeof text !== "string" || byteLength(text) > MAX_REACTION_BYTES) return null
  try { return fromObject(JSON.parse(text)) } catch { return null }
}

/** Reads a livekit-client TextStreamReader, at most `max` bytes. -> the text, or null when the header announces more
 *  or the text runs past it (reading stops there: leaving the loop cancels the stream) or the stream fails. */
export async function readReactionStream(reader, max = MAX_REACTION_BYTES) {
  if (!reader) return null
  const tooBig = typeof reader.info?.size === "number" && reader.info.size > max
  let text = "", bytes = 0
  try {
    for await (const chunk of reader) {
      if (tooBig) return null
      bytes += byteLength(String(chunk))
      if (bytes > max) return null
      text += chunk
    }
  } catch { return null }
  return tooBig ? null : text
}

