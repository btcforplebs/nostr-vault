// The Vault's search (iPhone VaultSearchBar + VaultSearchLogic), over your own things only, in every account signed in
// on this browser (Logen 2026-12-25; net/vault-search-session.js): every word typed has to be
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

/** One account's own posts, replies, articles and media that match, newest first (Haven's NIP-50 search,
 *  haven-go/search.go, each hit re-checked here). -> { notes, cut, failed } (`cut`: a store gave back a full page;
 *  `failed`: a store didn't answer) */
export async function ownMatches(stores, words, me, limit = 500) {
  let cut = false, failed = false
  const found = (await Promise.all(stores.map(async s => {
    const evs = await s.query({ kinds: NOTE_KINDS, authors: [me], search: words.join(" "), limit }).catch(() => { failed = true; return [] })
    if (evs.length >= limit) cut = true
    return evs
  }))).flat()
  const byId = new Map()
  for (const ev of found) if (NOTE_KINDS.includes(ev?.kind) && ev.pubkey === me && matchesNote(words, ev)) byId.set(ev.id, ev)
  return { notes: [...byId.values()].sort(newestFirst), cut, failed }
}
const newestFirst = (a, b) => b.created_at - a.created_at

/**
 * What the page draws, from each account's own matches and the notes it reposted, liked and bookmarked:
 * `accounts`: [{ pubkey, own: [event], cut, mine: { reposts, likes, bookmarks } | null }], the account in use first.
 * -> { posts, replies, articles, media, reposts, likes, bookmarks, hashtags, links, cut, who }. Your own notes are
 * newest first across the accounts; the rest keeps each account's order. Blocked authors are left out of what was
 * reposted, liked or bookmarked. `who`: section -> Map(note id, tag or URL -> [pubkey]), whose result each one is.
 */
export function shapeVault(accounts, query, blocked = new Set()) {
  const words = terms(query)
  const out = { ...Object.fromEntries(SECTIONS.map(s => [s.id, []])), cut: false, who: Object.fromEntries(SECTIONS.map(s => [s.id, new Map()])) }
  if (!words) return out
  const add = (section, key, pk) => { const m = out.who[section], had = m.get(key); if (!had) m.set(key, [pk]); else if (!had.includes(pk)) had.push(pk); return !had }
  const all = new Map() // note id -> { ev, pks }
  const count = (ev, pk) => { const had = all.get(ev.id); if (had) had.pks.add(pk); else all.set(ev.id, { ev, pks: new Set([pk]) }) }
  for (const a of accounts) {
    if (a.cut) out.cut = true
    for (const ev of a.own ?? []) {
      const kind = sectionOf(ev.kind), section = kind !== "notes" ? kind : isReply(ev) ? "replies" : "posts"
      if (add(section, ev.id, a.pubkey)) out[section].push(ev)
      count(ev, a.pubkey)
    }
  }
  if (accounts.length > 1) for (const s of ["posts", "replies", "articles", "media"]) out[s].sort(newestFirst)
  for (const section of ["reposts", "likes", "bookmarks"]) for (const a of accounts) for (const ev of a.mine?.[section] ?? []) {
    if (!NOTE_KINDS.includes(ev?.kind) || blocked.has(ev.pubkey) || !matchesNote(words, ev)) continue
    if (add(section, ev.id, a.pubkey)) out[section].push(ev)
    count(ev, a.pubkey)
  }
  const notes = [...all.values()].map(x => x.ev)
  out.hashtags = hashtags(notes, query)
  out.links = links(notes)
  if (accounts.length > 1) for (const { ev, pks } of all.values()) for (const pk of pks) {
    for (const t of hashtags([ev], query)) add("hashtags", t, pk)
    for (const l of links([ev])) add("links", l.url, pk)
  }
  return out
}

const keyOf = item => item.id ?? item.url ?? item
/** `next` (shapeVault) with what `shown` already had in its old order and what is new after it, sections too, so rows
 *  on screen stay where they are when more of your posts arrive. `next.order`: the sections as shown. */
export function keepOrder(shown, next) {
  const out = { ...next }
  for (const { id } of SECTIONS) {
    const at = new Map(shown[id].map((item, i) => [keyOf(item), i])), place = item => at.get(keyOf(item)) ?? Infinity
    out[id] = [...next[id]].sort((a, b) => { const x = place(a), y = place(b); return x === y ? 0 : x - y }) // stable: new ones keep theirs
  }
  const had = sectionsOf(shown).filter(s => shown[s.id].length).map(s => s.id)
  out.order = [...had, ...SECTIONS.map(s => s.id).filter(id => !had.includes(id))]
  return out
}
/** SECTIONS in the order `found` shows them. */
export const sectionsOf = found => found?.order ? found.order.map(id => SECTIONS.find(s => s.id === id)) : SECTIONS

/** One account's Vault searched in one go: ownMatches and shapeVault. `mine`: { reposts, likes, bookmarks }. */
export async function searchVault(stores, query, { me, blocked = new Set(), limit = 500, mine = null } = {}) {
  const words = terms(query)
  if (!words || !me) return shapeVault([], "")
  const { notes, cut } = await ownMatches(stores, words, me, limit)
  return shapeVault([{ pubkey: me, own: notes, cut, mine }], query, blocked)
}
