// Emoji reactions in voice rooms and on livestreams (voice room plan §5c, Logen go c6cc3969): one pure helper that
// turns arrivals from either transport into a few bubbles. Web goes first; Apple (Models/ReactionBurst.swift) and
// Android (data/model/ReactionBurst.kt) copy these rules and numbers.
//
// The contract, written once for all three apps:
// - Room (private): one reliable LiveKit data message, topic "nostr.reaction", whose payload is plain UTF-8: the emoji,
//   or one https URL of a custom emoji's picture. No JSON. At most 4096 bytes, per nostr-protocol/nips#2583;
//   net/voice-reactions.js has the details. Nothing is stored. The
//   sender, for the rate limit and mute, is the pubkey: the first 64 characters of the LiveKit identity.
//   Rooms show each one on the sender's face (addFaceReaction); streams float bubbles (addReaction).
// - Stream (public): kind 7, content = the emoji, tags ["a", <30311 address>, <relay>], ["p", <host>], ["k", "30311"].
//   Read with its own filter {kinds:[7], "#a":[address], since: now-60}, never mixed into the chat's REQ.
// - The numbers: REACTIONS below.
//
// Input, from either transport: { id, from: pubkey, emoji, at: ms, mine }. Rooms use a random id; streams the event id.

export const REACTIONS = Object.freeze({
  senderMax: 5, // at most 5 from one person…
  senderWindowMs: 2000, // …in any 2 s; the rest are dropped silently
  groupMs: 3000, // the same emoji inside 3 s folds into one bubble; each arrival restarts its 3 s fade
  maxBubbles: 4, // a fifth distinct emoji replaces the bubble with the smallest count (the oldest of those)
  backlogMs: 10000, // anything older than 10 s when it arrives never floats (the first REQ answer, a rejoin)
  sendGapMs: 300, // at most one tap per 300 ms goes out
  faces: 3, // a bubble shows its first 3 senders
  burstMax: 20, // at most 20 accepted per second across everyone (fresh keys walk around senderMax); yours always go
  memoryMax: 2000, // seen ids and tracked senders each stay under this; past it the oldest half goes
})

export const QUICK_REACTIONS = Object.freeze(["🔥", "😂", "👏", "❤️", "😮", "🎉"]) // 🎉 fills in when your default is one of them
/** The quick bar: your default reaction first (Settings › Reactions), then the rest, 6 in all, no repeats. */
export const quickBar = (preferred = "❤️") => [preferred, ...QUICK_REACTIONS.filter(e => e !== preferred)].slice(0, 6)

// NIP-29 AV reactions (nips#2583): only code points with the Unicode Emoji or Emoji_Component property, U+200D (ZWJ)
// and U+FE0F (VS16). Those alone also pass "1" and "#", so the grapheme must look like an emoji too: a pictograph, a
// flag letter, or a keycap (U+20E3).
const EMOJI_ONLY = /^[\p{Emoji}\p{Emoji_Component}\u200D\uFE0F]+$/u
const LOOKS = /\p{Extended_Pictographic}|\p{Regional_Indicator}|\u20E3/u
/** One emoji grapheme of at most 32 UTF-16 code units, else "". Never anything else: a reaction is drawn as an emoji,
 *  never as text or HTML. */
export function oneEmoji(s) {
  if (typeof s !== "string" || s.length > 32) return ""
  const g = [...new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(s.trim())]
  if (g.length !== 1) return ""
  const e = g[0].segment
  return EMOJI_ONLY.test(e) && LOOKS.test(e) ? e : ""
}

/** A fresh burst: one per room or stream on screen. */
export const newBurst = () => ({ seen: new Set(), senders: new Map(), recent: [], bubbles: [] })

/** Keeps memory bounded however many ids or fresh keys arrive: called on every path that remembers something. */
function trim(b, now) {
  if (b.seen.size > REACTIONS.memoryMax) b.seen = new Set([...b.seen].slice(-REACTIONS.memoryMax / 2))
  if (b.senders.size > REACTIONS.memoryMax) {
    for (const [k, ts] of b.senders) if (!ts.length || now - ts[ts.length - 1] >= REACTIONS.senderWindowMs) b.senders.delete(k)
    if (b.senders.size > REACTIONS.memoryMax) b.senders = new Map([...b.senders].slice(-REACTIONS.memoryMax / 2))
  }
}

/** The bubbles still on screen at `now` (each lasts groupMs after its last arrival), oldest first. Pure. */
export const liveBubbles = (b, now) => b.bubbles.filter(x => now - x.lastAt < REACTIONS.groupMs)

/** When the next bubble fades, in ms from `now`, or null when none is up (no timer runs then). */
export function nextFade(b, now) {
  const up = liveBubbles(b, now)
  return up.length ? Math.max(0, Math.min(...up.map(x => x.lastAt + REACTIONS.groupMs - now))) : null
}

/** The emoji a reaction shows as: one emoji, or for a custom emoji its picture's https URL (checked on the wire,
 *  net/voice-reactions.js cleanEmojiUrl; emoji and custom.url are the same). "" when neither. */
const shownEmoji = r => (r.custom ? (typeof r.custom.url === "string" && r.custom.url.startsWith("https://") && r.emoji === r.custom.url ? r.emoji : "") : oneEmoji(r.emoji))

/** The gates every reaction passes (mutates `b`): a repeat id, a bad emoji, a sender over 5 in 2 s, more than 20 in
 *  1 s from everyone (not yours), anything older than 10 s. -> the emoji to show, or "" when dropped. */
function admit(b, r, now) {
  if (!r?.id || !r.from || b.seen.has(r.id)) return ""
  const emoji = shownEmoji(r)
  if (!emoji) return ""
  trim(b, now)
  if (!r.mine && now - (r.at ?? now) > REACTIONS.backlogMs) { b.seen.add(r.id); return "" }
  const recent = (b.senders.get(r.from) ?? []).filter(t => now - t < REACTIONS.senderWindowMs)
  if (recent.length >= REACTIONS.senderMax) { b.senders.set(r.from, recent); return "" }
  b.recent = (b.recent ?? []).filter(t => now - t < 1000)
  if (!r.mine && b.recent.length >= REACTIONS.burstMax) return ""
  b.seen.add(r.id)
  b.recent.push(now)
  recent.push(now); b.senders.set(r.from, recent)
  return emoji
}

/**
 * Takes one reaction into the burst (mutates `b`). -> true when the screen changes. Drops: a repeat id (the same kind 7
 * from every relay, or your own echo), a bad emoji, a sender over 5 in 2 s, more than 20 in 1 s from everyone
 * (not yours), anything older than 10 s.
 */
export function addReaction(b, r, now) {
  const emoji = admit(b, r, now)
  if (!emoji) return false
  b.bubbles = liveBubbles(b, now)
  const have = b.bubbles.find(x => x.emoji === emoji)
  if (have) {
    have.count++; have.lastAt = now
    if (!have.faces.includes(r.from) && have.faces.length < REACTIONS.faces) have.faces.push(r.from)
    have.mine ||= !!r.mine
    return true
  }
  if (b.bubbles.length >= REACTIONS.maxBubbles) {
    const out = b.bubbles.reduce((a, x) => (x.count < a.count || (x.count === a.count && x.startAt < a.startAt) ? x : a))
    b.bubbles = b.bubbles.filter(x => x !== out)
  }
  b.bubbles.push({ key: r.id, emoji, count: 1, faces: [r.from], startAt: now, lastAt: now, mine: !!r.mine })
  return true
}

// ---- On the face (voice rooms, Logen go e11876a8) ----
// In a voice room a reaction shows on the sender's own face, where the mute mark sits: it pops in and fades each time
// they send one (the same gates as above: 5 per 2 s per sender), the newest replacing the last. No floating bubbles in
// rooms; livestreams keep the bubbles.

/** How long one face reaction stays up. The CSS animation (group-voice.css .voice-face-reaction) runs this long. */
export const FACE_REACTION_MS = 2000

/** Takes one reaction onto its sender's face (mutates `b`, a newBurst()). -> true when the screen changes. */
export function addFaceReaction(b, r, now) {
  const emoji = admit(b, r, now)
  if (!emoji) return false
  b.faces ??= new Map()
  for (const [pk, x] of b.faces) if (now - x.at >= FACE_REACTION_MS) b.faces.delete(pk)
  b.faces.delete(r.from) // re-inserted last: the Map stays in arrival order
  b.faces.set(r.from, { key: r.id, emoji, ...(r.custom ? { custom: r.custom } : {}), at: now, mine: !!r.mine })
  return true
}

/** The face reactions up at `now`: Map pubkey -> { key, emoji, custom?, at, mine }. Pure. */
export function liveFaces(b, now) {
  const out = new Map()
  for (const [pk, x] of b.faces ?? []) if (now - x.at < FACE_REACTION_MS) out.set(pk, x)
  return out
}

/** When the next face reaction ends, in ms from `now`, or null when none is up (no timer runs then). */
export function nextFaceFade(b, now) {
  const up = [...liveFaces(b, now).values()]
  return up.length ? Math.max(0, Math.min(...up.map(x => x.at + FACE_REACTION_MS - now))) : null
}

/** The local send throttle: -> a function that says whether a tap at `now` may go out (one per 300 ms). */
export function sendGate() {
  let last = -Infinity
  return now => (now - last >= REACTIONS.sendGapMs ? ((last = now), true) : false)
}
