// Group chats in the Messages search (search audit 2026-12-25, finding 3): joined groups by name, and group messages
// by their text, over what net/groups.js already holds. The typed words never leave the page: nothing here asks a
// relay, a search server or the signer, and searching reads no extra history (that loads when a group's chat opens).
import { fold } from "./dm-search.js"
import { groupKey } from "./group-ref.js"
import { FOLDS } from "./group-web-fold.js"

/** A joined group's name as its row shows it. */
export const groupName = (g, e) => g.groups.get(groupKey(e.ref))?.info?.name ?? e.name ?? e.ref.id

/**
 * The joined groups of `g` (groups.js getGroups) that match `query`, in the list's order -> [{ entry, hit }], or null
 * for an empty query. `hit` is the newest message whose text matches, or null when only the name did. `me`: the account
 * on screen; another account's groups never match. `foldOf` (group-web-fold.js groupFold): a message folded behind
 * Reveal (outside your web, blocked, muted) is not searched, so a search can't show or hint at its words.
 */
export function searchGroups(g, query, { me, foldOf }) {
  const q = fold(query)
  if (!q) return null
  if (!me || g.me !== me) return []
  const out = []
  for (const entry of g.entries) {
    const hit = (g.groups.get(groupKey(entry.ref))?.messages ?? []).findLast(m => fold(m.text).includes(q) && foldOf(m) === FOLDS.shown) ?? null
    if (hit || fold(groupName(g, entry)).includes(q)) out.push({ entry, hit })
  }
  return out
}
