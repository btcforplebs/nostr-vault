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

/** A kind 5's { ids }: the reactions it takes back (its valid `e`s). null when it names none. Whose they are is
 *  checked where they are counted (takenBack): only a reaction's own author can take it back. */
export function parseDeletion(ev) {
  if (ev?.kind !== 5 || !Array.isArray(ev.tags)) return null
  const ids = [...new Set(ev.tags.filter(t => Array.isArray(t) && t[0] === "e" && HEX64.test(t[1] ?? "")).map(t => t[1]))]
  return ids.length ? { ids } : null
}

/** The reaction ids taken back: named by a deletion (`{ from, ids }`) from that reaction's own author. Kept whatever
 *  the order they arrived in, so an older copy of a reaction never comes back after its take-back. */
export function takenBack(reactions, deletions) {
  const author = new Map(reactions.map(r => [r.id, r.from]))
  const out = new Set()
  for (const d of deletions) for (const id of d.ids ?? []) if (author.get(id) === d.from) out.add(id)
  return out
}

/** How a reaction's content reads on a chip: "", "+", "+1" and hearts are ❤️, "-" is 👎; anything else as sent. */
export const chipEmoji = emoji => (["", "+", "+1", "❤"].includes(emoji) ? "❤️" : emoji === "-" ? "👎" : emoji)

/**
 * The chips for one message: one per emoji, with how many people sent it, whether you did, and who (for the title).
 * `reactions`: { id, from, target, emoji, url? } (any order). Each person counts once per emoji; a blocked person's
 * don't count; `deleted` reaction ids (kind 5, undone) are left out. Most first, then the one that came first.
 * -> [{ emoji, url, count, mine, from: [pubkey], mineIds?: [your reaction ids under it] }]
 */
export function chipsFor(reactions, target, { me = "", blocked = new Set(), deleted = new Set() } = {}) {
  const by = new Map()
  for (const r of reactions ?? []) {
    if (r?.target !== target || deleted.has(r.id) || blocked.has(r.from)) continue
    const emoji = chipEmoji(r.emoji)
    if (!by.has(emoji)) by.set(emoji, { emoji, url: "", from: [], first: by.size, ids: [] })
    const c = by.get(emoji)
    if (me && r.from === me) c.ids.push(r.id) // every one of yours, so taking it back takes them all
    if (c.from.includes(r.from)) continue
    c.from.push(r.from)
    if (!c.url && r.url) c.url = r.url
  }
  return [...by.values()].sort((a, b) => b.from.length - a.from.length || a.first - b.first)
    .map(({ emoji, url, from, ids }) => ({ emoji, url, count: from.length, mine: !!me && from.includes(me), from, ...(ids.length ? { mineIds: ids } : {}) }))
}

/** A conversation's chips: `reactions` the DM state's (dms.js, by wrap id: { rid, from, peer, reaction }), those in
 *  `peer`'s conversation only (a reaction filed in another room never lands on this one's message, even naming its
 *  id). -> rid => chips (chipsFor), each message's worked out once. */
export function dmReactionsFor(reactions, peer, opts = {}) {
  const here = [...(reactions?.values?.() ?? [])].filter(r => r?.peer === peer)
  const list = here.filter(r => r.reaction).map(r => ({ id: r.rid ?? r.id, from: r.from, ...r.reaction }))
  const deleted = takenBack(list, here.filter(r => r.deletion).map(r => ({ from: r.from, ids: r.deletion.ids })))
  opts = { ...opts, deleted }
  const done = new Map()
  return rid => {
    if (!rid || !list.length) return []
    if (!done.has(rid)) done.set(rid, chipsFor(list, rid, opts))
    return done.get(rid)
  }
}

/** A group chat's chips: `reactions` the group's (groups.js, by event id: { id, from, target, emoji, url? }), less the
 *  ones `deletions` ({ from, ids } by event id) take back.
 *  -> message id => chips, each worked out once. */
export function groupReactionsFor(reactions, opts = {}, deletions = null) {
  const list = [...(reactions?.values?.() ?? [])]
  opts = { ...opts, deleted: takenBack(list, [...(deletions?.values?.() ?? [])]) }
  const done = new Map()
  return id => {
    if (!id || !list.length) return []
    if (!done.has(id)) done.set(id, chipsFor(list, id, opts))
    return done.get(id)
  }
}

/** What a pick on a held bubble does, from its chips: take back your reactions with that emoji (`remove`: their ids,
 *  Apple: picking your own emoji again takes it back), or react with it. */
export function pickAction(chips, emoji) {
  const shown = chipEmoji(String(emoji ?? "").trim())
  const mine = (chips ?? []).find(c => c.emoji === shown && c.mineIds?.length)
  return mine ? { remove: [...mine.mineIds] } : { react: emoji }
}
