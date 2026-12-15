// Emoji reactions inside a group voice room (voice room plan §5): a LiveKit data message to the people in the room
// now, nothing stored, through the same LiveKit server that already carries the audio. Pure, for tests;
// net/groups-voice.js sends and receives.
//
// The wire (NIP-29 "Reactions in AV spaces", nostr-protocol/nips#2583 with staab's rules, Tod 139e9611):
// - Sent as one reliable data message (livekit-client publishData) to the whole room on topic "nostr.reaction", at
//   most 4096 bytes: {"t":"react","e":"🔥"}. A NIP-30 custom emoji has e ":<shortcode>:" and custom {shortcode, url
//   (https, ≤1024), set? ("30030:<pubkey>:<d>")}. No nonce: LiveKit delivers each reliable packet once.
// - Not a text stream: any participant could tie up receivers with a stream that never ends (staab, nips#2583).
// - Read: data messages on "nostr.reaction" only. The old nv.reaction and edufeed.call topics are gone.
// - The sender is the packet's participant identity's first 64 characters (its pubkey), never the payload. A message
//   with no participant or identity (livekit-client doesn't know the sender yet) is dropped.
import { oneEmoji } from "./reaction-burst.js"

export const REACTION_TOPIC = "nostr.reaction"
/** The cap on one reaction packet. */
export const MAX_REACTION_BYTES = 4096

const SHORTCODE = /^[A-Za-z0-9_-]{1,64}$/
const SET_ADDRESS = /^30030:[0-9a-f]{64}:[^\s]{1,256}$/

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

/** The bytes a reaction goes out as, or null: one emoji, or a valid custom emoji (`custom`). */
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
  const bytes = new TextEncoder().encode(JSON.stringify(msg))
  return bytes.length <= MAX_REACTION_BYTES ? bytes : null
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

/** A received packet as { emoji, custom? }, or null: another topic (Flotilla's chat, the old nv.reaction and others),
 *  over 4096 bytes, not UTF-8 JSON, `t` other than "react", not exactly one emoji, or a custom emoji that breaks the
 *  NIP's rules. */
export function decodeRoomReaction(payload, topic) {
  if (topic !== REACTION_TOPIC || !payload || !(payload.length <= MAX_REACTION_BYTES)) return null
  try { return fromObject(JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(payload))) } catch { return null }
}
