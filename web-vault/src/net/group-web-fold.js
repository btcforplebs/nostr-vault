// Which group chat messages fold behind a Reveal button (Logen 2026-12-08, ref 7e4c2741). The rule is the Apple app's
// (Models/Groups/GroupWebFold.swift; RESEARCH/NV_GROUP_WOT_REVEAL_2026_12_08.md), on the web's trust set: the one
// Messages uses (components/useDmTrust.js), so Settings › Who Can Reach You › Follow Distance sets how many hops out a
// group chat trusts too. Read-only; nothing here signs or fetches.
//
// - shown: your own message, a message you revealed, and anyone inside that set (web-trust.js insideWeb: fails closed
//   to your follows while the web loads; a key whose secret is published is never inside).
//   A blocked person, or a muted word, hashtag or thread (web-gate.js isMutedNote) folds with its own label rather
//   than vanishing, so the conversation still reads in order. Until the block list has loaded (useBlocks().loaded),
//   every message that isn't yours or revealed folds: a follow you blocked must not show while the list is on its way.
// - outside: everyone else. Group members and admins get no exception: membership is not trust.
// A folded message shows none of its words, photos or videos and no avatar picture, until Reveal. Reveal opens that one
// message, for as long as the chat is open.
import { insideWeb } from "./web-trust.js"
import { isMutedNote } from "./web-gate.js"
import { mediaType } from "./media.js"

export const FOLDS = Object.freeze({ shown: "shown", outside: "outside", blocked: "blocked" })

/**
 * One chat row's fold. `m`: a chat row ({ id, from, text, tags, mine }, GroupChatScreen chatRows). `trusted`: the trust
 * set (useDmTrust), null while it loads. `blocked`: the muteSet (useBlocks), carrying words/hashtags/threads.
 * `blocksLoaded`: false while that list is still loading (then only your own and revealed messages show).
 * `revealed`: ids opened with Reveal. -> FOLDS value
 */
export function groupFold(m, { me = null, follows = [], trusted = null, blocked = null, blocksLoaded = true, revealed = new Set() } = {}) {
  // Apple order (GroupWebFold.swift): yours or revealed first, so Reveal opens a blocked or muted row too. Blocking
  // someone still folds what you had revealed: the chat clears `revealed` when the block list changes.
  if (!m || m.mine || (me && m.from === me) || revealed.has(m.id)) return FOLDS.shown
  if (blocked?.has?.(m.from) || isMutedNote({ id: m.id, content: m.text ?? "", tags: m.tags ?? [] }, blocked ?? {})) return FOLDS.blocked
  if (!blocksLoaded) return FOLDS.outside
  return insideWeb(m.from, trusted, { me, follows }) ? FOLDS.shown : FOLDS.outside
}

/** Every row's fold, by id: the split the chat draws from. -> Map id -> FOLDS value */
export function splitGroupRows(rows, opts) {
  return new Map((rows ?? []).map(m => [m.id, groupFold(m, opts)]))
}

/** A NIP-92 imeta tag's media kind, from its `m` (mime) and else its url's extension: "image" | "video" | "". */
function imetaType(parts) {
  const field = k => parts.find(p => typeof p === "string" && p.startsWith(k + " "))?.slice(k.length + 1).trim() ?? ""
  const mime = field("m").toLowerCase()
  return mime.startsWith("image/") ? "image" : mime.startsWith("video/") ? "video" : mediaType(field("url"))
}

/** Each link a message's NIP-92 imeta tags name -> "image" | "video" | "". */
export function imetaTypes(tags = []) {
  const meta = new Map()
  for (const t of tags ?? []) if (Array.isArray(t) && t[0] === "imeta") {
    const url = t.find(p => typeof p === "string" && p.startsWith("url "))?.slice(4).trim()
    if (url) meta.set(url, imetaType(t.slice(1)))
  }
  return meta
}

/** What a folded message holds, from its text and tags alone: link extensions, and NIP-92 imeta (a Blossom link has no
 *  extension; its imeta `m` says what it is, as Apple reads it). Nothing is fetched or probed. */
export function foldContents(text = "", tags = []) {
  const meta = imetaTypes(tags)
  const words = String(text).split(/(\s+)/)
  let photos = 0, videos = 0, rest = ""
  const counted = new Set()
  const count = (url, type) => {
    if (counted.has(url)) return
    counted.add(url)
    if (type === "image") photos++
    else if (type === "video") videos++
  }
  for (const w of words) {
    const type = /^https?:\/\//i.test(w) ? (meta.get(w) || mediaType(w)) : null
    if (type) count(w, type)
    else rest += w
  }
  for (const [url, type] of meta) if (type) count(url, type) // imeta media the text doesn't link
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

/** A message's one line outside its chat (the Groups inbox row, a browser notice): null when `fold` is shown (use its
 *  words), else the same label the folded row shows, so nothing folded leaks past Reveal. Android and Apple twin:
 *  GroupWebFold.outsideLine (#3280, #3285). */
export function outsideLine(fold, m) {
  if (!fold || fold === FOLDS.shown) return null
  return foldLabel(fold, foldContents(m?.text ?? "", m?.tags ?? []))
}
