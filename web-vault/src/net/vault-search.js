// The Vault's search (iPhone VaultSearchBar + VaultSearchLogic), over your own things only: every word typed has to be
// in a note's text or its title/summary/subject tags. It reads only this browser's relay (Haven's
// NIP-50 search, haven-go/search.go) and re-checks each hit here, as the phone does with its own stores.

import { rankTags } from "./people-rank.js"
import { isReply } from "./feed-filters.js"

export const ARTICLE_KIND = 30023
/** NIP-68 pictures, NIP-71 videos (normal and short), the older addressable video kinds (VaultSearchLogic.mediaKinds). */
export const MEDIA_KINDS = [20, 21, 22, 34235, 34236]
/** Notes, comments, polls, highlights, articles and media. Reposts are left out: their content is another note's JSON. */
export const NOTE_KINDS = [1, 1068, 1111, 9802, ARTICLE_KIND, ...MEDIA_KINDS]

export const SECTIONS = [
  { id: "posts", title: "Posts" },
  { id: "replies", title: "Replies" },
  { id: "articles", title: "Articles" },
  { id: "media", title: "Media" },
  { id: "reposts", title: "Reposts" },
  { id: "likes", title: "Likes" },
  { id: "bookmarks", title: "Bookmarks" },
  { id: "hashtags", title: "Hashtags" },
  { id: "links", title: "Links" },
]

/** The words to find, lowercased, or null under two characters (one character matches nearly everything). */
export function terms(query) {
  const q = String(query ?? "").trim().toLowerCase()
  if (q.length < 2) return null
  const t = q.split(/\s+/).filter(Boolean)
  return t.length ? t : null
}

/** Each word somewhere in one of the fields ("jane doe" finds name "jane" + nip05 "doe@x"). */
export const matchesFields = (words, fields) => {
  const hay = fields.filter(f => typeof f === "string").map(f => f.toLowerCase())
  return words.every(w => hay.some(h => h.includes(w)))
}

/** A note's searchable text: content plus title, summary and subject, what haven-go's searchText reads. */
export function matchesNote(words, ev) {
  const parts = [ev.content ?? "", ...(ev.tags ?? []).filter(t => ["title", "summary", "subject"].includes(t[0]) && typeof t[1] === "string").map(t => t[1])]
  return matchesFields(words, [parts.join("\n")])
}

export const sectionOf = kind => kind === ARTICLE_KIND ? "articles" : MEDIA_KINDS.includes(kind) ? "media" : "notes"

/** `#word` hashtags in text, lowercased. */
export const hashtagsInText = text => [...String(text ?? "").matchAll(/#([\p{L}\p{N}_]+)/gu)].map(m => m[1].toLowerCase())

/** Hashtags on the matched notes that contain a word of the query (# ignored), from text and t tags: a tag that is
 *  exactly a word of the query first, then the one most notes carry, then A-Z (people-rank.js rankTags). */
export function hashtags(notes, query) {
  const words = String(query ?? "").toLowerCase().replace(/#/g, " ").split(/\s+/).filter(Boolean)
  if (!words.length) return []
  const counts = new Map()
  for (const n of notes) {
    const tags = new Set([...hashtagsInText(n.content), ...(n.tags ?? []).filter(t => t[0] === "t" && t[1]).map(t => t[1].toLowerCase())])
    for (const t of tags) if (words.some(w => t.includes(w))) counts.set(t, (counts.get(t) ?? 0) + 1)
  }
  const exact = new Set(words)
  return rankTags(counts, "").sort((a, b) => exact.has(b) - exact.has(a)) // stable: count, then A-Z, inside each
}

/** Sentence punctuation after a URL isn't part of it; a ) or ] is only when the URL has more closers than openers. */
export function trimUrl(raw) {
  let url = raw
  const count = (s, c) => s.split(c).length - 1
  for (;;) {
    const last = url.at(-1)
    if (last && ".,;:!?\"'".includes(last)) url = url.slice(0, -1)
    else if ((last === ")" && count(url, ")") > count(url, "(")) || (last === "]" && count(url, "]") > count(url, "["))) url = url.slice(0, -1)
    else return url
  }
}

/** Links in the matched notes, each URL once, in note order. */
export function links(notes) {
  const seen = new Set(), out = []
  for (const n of notes) for (const m of String(n.content ?? "").matchAll(/https?:\/\/\S+/g)) {
    const url = trimUrl(m[0])
    if (seen.has(url)) continue
    seen.add(url)
    out.push({ url, title: url.replace(/^https?:\/\//, ""), noteId: n.id })
  }
  return out
}

/**
 * Search your own things in this browser's relay (Logen 12-02: the Vault search covers only your own stuff): your
 * posts, replies, articles and media (asked by author with Haven's NIP-50 search, haven-go/search.go), then the notes
 * you reposted, liked and bookmarked (`mine`, vault-mine.js loadMine, matched here). Other added accounts don't count.
 * -> { posts, replies, articles, media, reposts, likes, bookmarks, hashtags, links, cut }, each newest first; blocked
 * authors are left out of what you reposted, liked or bookmarked.
 */
export async function searchVault(stores, query, { me, blocked = new Set(), limit = 500, mine = null } = {}) {
  const words = terms(query)
  const empty = Object.fromEntries([...SECTIONS.map(s => [s.id, []]), ["cut", false]])
  if (!words || !me) return empty
  const search = words.join(" ")
  let cut = false // a store gave back a full page: there may be more than is shown
  const found = (await Promise.all(stores.map(async s => {
    const evs = await s.query({ kinds: NOTE_KINDS, authors: [me], search, limit }).catch(() => [])
    if (evs.length >= limit) cut = true
    return evs
  }))).flat()
  const byId = new Map()
  for (const ev of found) if (NOTE_KINDS.includes(ev?.kind) && ev.pubkey === me && matchesNote(words, ev)) byId.set(ev.id, ev)
  const own = [...byId.values()].sort((a, b) => b.created_at - a.created_at)
  const theirs = list => (list ?? []).filter(ev => NOTE_KINDS.includes(ev?.kind) && !blocked.has(ev.pubkey) && matchesNote(words, ev))
  const reposts = theirs(mine?.reposts), likes = theirs(mine?.likes), bookmarks = theirs(mine?.bookmarks)
  const all = [...own, ...reposts, ...likes, ...bookmarks]
  const seen = new Set(), notes = all.filter(e => !seen.has(e.id) && seen.add(e.id))
  return {
    posts: own.filter(e => sectionOf(e.kind) === "notes" && !isReply(e)),
    replies: own.filter(e => sectionOf(e.kind) === "notes" && isReply(e)),
    articles: own.filter(e => sectionOf(e.kind) === "articles"),
    media: own.filter(e => sectionOf(e.kind) === "media"),
    reposts, likes, bookmarks,
    hashtags: hashtags(notes, query),
    links: links(notes),
    cut,
  }
}
