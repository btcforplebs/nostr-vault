// Relay hints (NIP-10, NIP-18, NIP-65) on what the web signs: an e or q tag says where the note it points at can be
// found, a p tag where the person publishes. Each is the person's first outbox relay (their kind 10002, public wss://
// only, never this machine's or a home-network relay). Outbox model, web row W-O4: the web wrote "" in every slot.
// A hint already set (a reply's root hint, a comment's) is kept; a person whose list isn't found gets none.
import { INBOX_KINDS, lookupHints } from "./inbox-targets.js"

const HEX64 = /^[0-9a-f]{64}$/
// The hint lookup waits less than the inbox send (3 s): this one runs before signing, so a like or reply to someone
// whose list isn't held yet is held at most this long.
export const HINT_WAIT_MS = 1500

/** Whose relay each tag's hint names: e tag -> its author slot (marker form, NIP-10), or for a like or repost the
 *  one person it tags; q tag -> its author slot (NIP-18); p tag -> that person. null: no hint for this tag. */
export function hintAuthor(tag, kind, firstP) {
  if (tag[0] === "p") return HEX64.test(tag[1] ?? "") ? tag[1] : null
  if (tag[0] === "q") return HEX64.test(tag[3] ?? "") ? tag[3] : null
  if (tag[0] !== "e") return null
  if (HEX64.test(tag[4] ?? "")) return tag[4]
  return [6, 7, 16].includes(kind) && tag.length <= 3 ? firstP : null
}

/** `tags` with an empty hint slot filled from `hints` (Map pubkey -> url). Never changes a hint already set, a tag's
 *  other slots or the tags' order. */
export function fillHints(tags, kind, hints) {
  const firstP = tags.find(t => t[0] === "p" && HEX64.test(t[1] ?? ""))?.[1] ?? null
  return tags.map(t => {
    if (!["e", "q", "p"].includes(t[0]) || (t[2] ?? "") !== "") return t
    const url = hints.get(hintAuthor(t, kind, firstP))
    if (!url) return t
    const out = [...t]
    while (out.length < 2) out.push("")
    out[2] = url
    return out
  })
}

/** The people whose hints `tags` would carry (fillHints). */
export function hintPeople(tags, kind) {
  const firstP = tags.find(t => t[0] === "p" && HEX64.test(t[1] ?? ""))?.[1] ?? null
  return [...new Set(tags.filter(t => (t[2] ?? "") === "").map(t => hintAuthor(t, kind, firstP)).filter(Boolean))]
}

/** An unsigned event's tags with relay hints (for a kind that reaches people, INBOX_KINDS). Never throws: a failed
 *  lookup leaves the tags as they were. -> tags */
export async function withRelayHints(tags, kind, { vault, relays = [], lookup = lookupHints, wait = HINT_WAIT_MS } = {}) {
  try {
    if (!INBOX_KINDS.has(kind)) return tags
    const people = hintPeople(tags, kind)
    if (!people.length) return tags
    return fillHints(tags, kind, await lookup(people, { vault, relays, wait }))
  } catch {
    return tags
  }
}

/** Tags with every e, q and p hint slot emptied: two builds of the same note compare equal whether or not one got
 *  its hints (sync.js sameUnsent). */
export const unhinted = tags => (tags ?? []).map(t => (["e", "q", "p"].includes(t[0]) && t.length > 2 ? [t[0], t[1], "", ...t.slice(3)] : t))
  .map(t => (t[0] === "p" && t.length === 3 && t[2] === "" ? t.slice(0, 2) : t))
