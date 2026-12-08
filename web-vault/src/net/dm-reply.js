// Replying to a message in a DM or a multi-person DM: plain NIP-17. The reply's kind 14 (or kind 15 file message)
// carries one `["e", <parent rumor id>, ""]`, the parent's rumor id as every client computes it (dms.js `rid`), the
// same id a reaction names. No relay hint (the rumor is never on a relay) and no q tag (that is for group chats).
// Apple and Android are to match this shape (Tod, 2026-12-08).
const HEX64 = /^[0-9a-f]{64}$/

/** The tag a reply carries; [] when there is no parent to name. */
export const replyTags = parentRid => (HEX64.test(parentRid ?? "") ? [["e", parentRid, ""]] : [])

/** The parent a kind 14 / 15 rumor replies to: its first e tag naming a 64-hex id, else null. Another client's
 *  "mention" e tag isn't a reply. */
export function replyOf(rumor) {
  if (rumor?.kind !== 14 && rumor?.kind !== 15) return null
  const t = (rumor.tags ?? []).find(t => Array.isArray(t) && t[0] === "e" && HEX64.test(String(t[1] ?? "").toLowerCase()) && t[3] !== "mention")
  return t ? t[1].toLowerCase() : null
}

/** The message a reply names, from the thread on screen (by rumor id); null when it isn't there (not opened, blocked,
 *  or from before what was read). */
export const parentIn = (rows, rid) => (rid ? rows.find(m => m.rid === rid) ?? null : null)

