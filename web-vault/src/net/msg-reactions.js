// Reactions on messages (kind 7, NIP-25) in DMs (a NIP-17 rumor, sealed and wrapped like a message) and group chats
// (NIP-29, `h`-tagged): read from the event, and summed per message as the chips on a bubble's corner.
// The target is the message's own id: a DM message's rumor id (the unsigned kind 14/15 id every client computes), a
// group message's event id.
import { reactionCode } from "./custom-emoji.js"

const HEX64 = /^[0-9a-f]{64}$/
/** A reaction's content is an emoji or a :shortcode:, never a message: anything longer is not a reaction. */
export const MAX_REACTION = 64

/** A kind 7's { target, emoji, url }: the message it reacts to (its last valid `e`, NIP-25), its content as given
 *  ("" / "+" are a like), and the picture of a NIP-30 :shortcode: (its `emoji` tag, https only). null when it isn't a
 *  reaction to a message: no target, or content past MAX_REACTION. */
export function parseReaction(ev) {
  if (ev?.kind !== 7 || !Array.isArray(ev.tags) || typeof ev.content !== "string") return null
  const target = ev.tags.filter(t => Array.isArray(t) && t[0] === "e" && HEX64.test(t[1] ?? "")).at(-1)?.[1]
  if (!target || [...ev.content].length > MAX_REACTION) return null
  const emoji = ev.content.trim()
  const code = reactionCode(emoji)
  const url = code ? ev.tags.find(t => t[0] === "emoji" && t[1] === code && /^https:\/\//i.test(t[2] ?? ""))?.[2] ?? "" : ""
  return { target, emoji, ...(url ? { url } : {}) }
}

/** How a reaction's content reads on a chip: "", "+", "+1" and hearts are ❤️, "-" is 👎; anything else as sent. */
export const chipEmoji = emoji => (["", "+", "+1", "❤"].includes(emoji) ? "❤️" : emoji === "-" ? "👎" : emoji)

/**
 * The chips for one message: one per emoji, with how many people sent it, whether you did, and who (for the title).
 * `reactions`: { id, from, target, emoji, url? } (any order). Each person counts once per emoji; a blocked person's
 * don't count; `deleted` reaction ids (kind 5, undone) are left out. Most first, then the one that came first.
 * -> [{ emoji, url, count, mine, from: [pubkey] }]
 */
export function chipsFor(reactions, target, { me = "", blocked = new Set(), deleted = new Set() } = {}) {
  const by = new Map()
  for (const r of reactions ?? []) {
    if (r?.target !== target || deleted.has(r.id) || blocked.has(r.from)) continue
    const emoji = chipEmoji(r.emoji)
    if (!by.has(emoji)) by.set(emoji, { emoji, url: "", from: [], first: by.size })
    const c = by.get(emoji)
    if (c.from.includes(r.from)) continue
    c.from.push(r.from)
    if (!c.url && r.url) c.url = r.url
  }
  return [...by.values()].sort((a, b) => b.from.length - a.from.length || a.first - b.first)
    .map(({ emoji, url, from }) => ({ emoji, url, count: from.length, mine: !!me && from.includes(me), from }))
}

/** A conversation's chips: `reactions` the DM state's (dms.js, by wrap id: { rid, from, peer, reaction }), those in
 *  `peer`'s conversation only (a reaction filed in another room never lands on this one's message, even naming its
 *  id). -> rid => chips (chipsFor), each message's worked out once. */
export function dmReactionsFor(reactions, peer, opts = {}) {
  const list = [...(reactions?.values?.() ?? [])].filter(r => r?.reaction && r.peer === peer).map(r => ({ id: r.rid ?? r.id, from: r.from, ...r.reaction }))
  const done = new Map()
  return rid => {
    if (!rid || !list.length) return []
    if (!done.has(rid)) done.set(rid, chipsFor(list, rid, opts))
    return done.get(rid)
  }
}

/** A group chat's chips: `reactions` the group's (groups.js, by event id: { id, from, target, emoji, url? }).
 *  -> message id => chips, each worked out once. */
export function groupReactionsFor(reactions, opts = {}) {
  const list = [...(reactions?.values?.() ?? [])]
  const done = new Map()
  return id => {
    if (!id || !list.length) return []
    if (!done.has(id)) done.set(id, chipsFor(list, id, opts))
    return done.get(id)
  }
}
