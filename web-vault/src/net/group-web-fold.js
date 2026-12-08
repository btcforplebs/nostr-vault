// Which group chat messages fold behind a Reveal button (Logen 2026-12-08, ref 7e4c2741). The rule is the Apple app's
// (Models/Groups/GroupWebFold.swift; RESEARCH/NV_GROUP_WOT_REVEAL_2026_12_08.md), on the web's trust set: the one
// Messages uses (components/useDmTrust.js), so Settings › Who Can Reach You › Follow Distance sets how many hops out a
// group chat trusts too. Read-only; nothing here signs or fetches.
//
// - shown: your own message, a message you revealed, and anyone inside that set (web-trust.js insideWeb: fails closed
//   to your follows while the web loads; a key whose secret is published is never inside).
// - blocked: a blocked person, or a muted word or thread (web-gate.js isMutedNote). It folds with its own label rather
//   than vanishing, so the conversation still reads in order.
// - outside: everyone else. Group members and admins get no exception: membership is not trust.
// A folded message shows none of its words, photos or videos and no avatar picture, until Reveal. Reveal opens that one
// message, for as long as the chat is open.
import { insideWeb } from "./web-trust.js"
import { isMutedNote } from "./web-gate.js"
import { mediaType } from "./media.js"

export const FOLDS = Object.freeze({ shown: "shown", outside: "outside", blocked: "blocked" })

/**
 * One chat row's fold. `m`: a chat row ({ id, from, text, mine }, GroupChatScreen chatRows). `trusted`: the trust set
 * (useDmTrust), null while it loads. `blocked`: the muteSet (useBlocks), carrying words/hashtags/threads.
 * `revealed`: ids opened with Reveal. -> FOLDS value
 */
export function groupFold(m, { me = null, follows = [], trusted = null, blocked = null, revealed = new Set() } = {}) {
  if (!m || m.mine || (me && m.from === me) || revealed.has(m.id)) return FOLDS.shown
  if (blocked?.has?.(m.from) || isMutedNote({ id: m.id, content: m.text ?? "", tags: [] }, blocked ?? {})) return FOLDS.blocked
  return insideWeb(m.from, trusted, { me, follows }) ? FOLDS.shown : FOLDS.outside
}

/** Every row's fold, by id: the split the chat draws from. -> Map id -> FOLDS value */
export function splitGroupRows(rows, opts) {
  return new Map((rows ?? []).map(m => [m.id, groupFold(m, opts)]))
}

/** What a folded message holds, from its text alone (link extensions; nothing is fetched or probed). */
export function foldContents(text = "") {
  const words = String(text).split(/(\s+)/)
  let photos = 0, videos = 0, rest = ""
  for (const w of words) {
    const type = /^https?:\/\//i.test(w) ? mediaType(w) : null
    if (type === "image") photos++
    else if (type === "video") videos++
    else rest += w
  }
  return { hasText: rest.trim().length > 0, photos, videos }
}

/** "Message from outside your web", "2 photos, video and message from outside your web", "Video from someone blocked
 *  or muted": the Apple label word for word (GroupWebFold.label). */
export function foldLabel(fold, { hasText, photos = 0, videos = 0 }) {
  const parts = []
  if (photos > 0) parts.push(photos === 1 ? "Photo" : `${photos} photos`)
  if (videos > 0) parts.push(videos === 1 ? "Video" : `${videos} videos`)
  if (hasText || !parts.length) parts.push("Message")
  const ws = parts.map((p, i) => (i === 0 ? p : p.toLowerCase()))
  const what = ws.length === 1 ? ws[0] : `${ws.slice(0, -1).join(", ")} and ${ws[ws.length - 1]}`
  return fold === FOLDS.blocked ? `${what} from someone blocked or muted` : `${what} from outside your web`
}

