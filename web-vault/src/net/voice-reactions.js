// Emoji reactions inside a group voice room (voice room plan §5): a LiveKit data message to the people in the room
// now, nothing stored, through the same LiveKit server that already carries the audio. Pure, for tests;
// net/groups-voice.js sends and receives.
//
// The wire (NIP-29 "Reactions in AV spaces", btcforplebs/nips#1, Logen go e11876a8):
// - Sent reliable, to the whole room, on topic "nostr.reaction": {"t":"react","e":"🔥","n":"<nonce>"}. A NIP-30 custom
//   emoji has e ":<shortcode>:" and custom {shortcode, url (https, ≤1024), set? ("30030:<pubkey>:<d>")}.
// - Read on "nostr.reaction", edufeed's "edufeed.call" (the same payload; other `t` values there are ignored) and the
//   old "nv.reaction" ({"e":"🔥"}, no nonce), so rooms with older NV apps and edufeed still show theirs.
// - Dedupe on sender + n (receivers key by `${pubkey}:${n}`); the sender is the LiveKit identity, never the payload.
import { oneEmoji } from "./reaction-burst.js"

export const REACTION_TOPIC = "nostr.reaction"
/** Every topic a room reaction is read from: the NIP, edufeed's call topic, and NV's old one. */
export const REACTION_TOPICS = Object.freeze([REACTION_TOPIC, "edufeed.call", "nv.reaction"])
/** The old NV payload ({"e"} only) was at most 64 bytes; a custom emoji's url alone may be 1024 characters. */
export const MAX_REACTION_BYTES = 2048
const LEGACY_MAX_BYTES = 64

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

/** A fresh nonce: 12 characters of [0-9a-z]. */
export function newNonce() {
  const bytes = new Uint8Array(12)
  globalThis.crypto.getRandomValues(bytes)
  return [...bytes].map(b => (b % 36).toString(36)).join("")
}

/** The bytes a reaction goes out as, or null: one emoji, or a valid custom emoji (`custom`). `n`: the nonce. */
export function encodeRoomReaction(emoji, { custom = null, n = newNonce() } = {}) {
  if (typeof n !== "string" || n.length < 1 || n.length > 32) return null
  let msg
  if (custom) {
    const c = cleanCustom(custom)
    if (!c) return null
    msg = { t: "react", e: `:${c.shortcode}:`, n, custom: c }
  } else {
    const e = oneEmoji(emoji)
    if (!e) return null
    msg = { t: "react", e, n }
  }
  const bytes = new TextEncoder().encode(JSON.stringify(msg))
  return bytes.length <= MAX_REACTION_BYTES ? bytes : null
}

/**
 * A received packet as { emoji, n, custom? }, or null: another topic (Flotilla's chat and others), too big, not UTF-8
 * JSON, `t` other than "react", a bad nonce, not exactly one emoji, or a custom emoji that breaks the NIP's rules. The
 * old nv.reaction {"e"} has no nonce (n: ""), so each one counts.
 */
export function decodeRoomReaction(payload, topic) {
  if (!REACTION_TOPICS.includes(topic) || !payload) return null
  const legacy = topic === "nv.reaction"
  if (payload.length > (legacy ? LEGACY_MAX_BYTES : MAX_REACTION_BYTES)) return null
  let o
  try { o = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(payload)) } catch { return null }
  if (!o || typeof o !== "object" || Array.isArray(o)) return null
  if (legacy && o.t === undefined) { const e = oneEmoji(o.e); return e ? { emoji: e, n: "" } : null }
  if (o.t !== "react" || typeof o.n !== "string" || o.n.length < 1 || o.n.length > 32) return null
  if (o.custom !== undefined) {
    const c = cleanCustom(o.custom)
    return c && o.e === `:${c.shortcode}:` ? { emoji: o.e, n: o.n, custom: c } : null
  }
  const e = oneEmoji(o.e)
  return e ? { emoji: e, n: o.n } : null
}
