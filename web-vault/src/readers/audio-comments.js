// Comments and likes on a song or a podcast item (Audio plan B7; iPhone AudioComments.swift + AudioCommentsLoader,
// Android data/audio/AudioComments.kt + AudioCommentsLoader): the same rules.
// - Song: NIP-22 root `A` = `kind:pubkey:d` (36787 / 31337); likes are NIP-25 kind 7 with an `a` tag.
// - Podcast show/episode: NIP-22 root `I` = its NIP-73 id; likes are NIP-25 kind 17 with `i`/`k`. Fountain writes
//   kind 1 notes with the same `i`, so those are read too (we write 1111).
// Who shows: the WoT gate at web + one hop out (web-gate.js judge, which also applies blocks and mutes), no boost bots,
// no dislikes, nothing dated more than ten minutes ahead.
import { judge, noteSubject } from "../net/web-gate.js"
import { pool, uniq } from "../net/pool.js"

export const COMMENT_KIND = 1111
export const NOTE_KIND = 1
export const REACTION_KIND = 7
export const EXTERNAL_REACTION_KIND = 17
export const MAX_FUTURE_SKEW = 600
export const MAX_SHOWN = 200

const NIP73 = { show: ["podcast:guid:", "podcast:guid"], episode: ["podcast:item:guid:", "podcast:item:guid"], publisher: ["podcast:publisher:guid:", "podcast:publisher:guid"] }

/** A song's target, when the address is `kind:pubkey:d` with a 64-hex key. -> { type: "track", value, kindValue,
 *  tagName: "a", author } or null */
export function trackTarget(address) {
  const s = String(address ?? "")
  const a = s.indexOf(":"), b = a < 0 ? -1 : s.indexOf(":", a + 1)
  if (a < 0 || b < 0) return null
  const kind = s.slice(0, a), pk = s.slice(a + 1, b), d = s.slice(b + 1)
  if (!/^\d+$/.test(kind) || !/^[0-9a-fA-F]{64}$/.test(pk) || !d) return null
  return { type: "track", value: s, kindValue: kind, tagName: "a", author: pk.toLowerCase(), hint: null }
}

/** A podcast item's target by its NIP-73 kind ("show" | "episode" | "publisher") and GUID; `hint` a URL to open. */
export function podcastTarget(kind, guid, hint = null) {
  const [prefix, k] = NIP73[kind] ?? []
  if (!prefix || !guid) return null
  return { type: "podcast", value: prefix + guid, kindValue: k, tagName: "i", author: null, hint: hint || null }
}

/** Fountain's kind 1 notes are read for podcasts only. */
export const readsNotes = t => t?.type === "podcast"
/** The like kind we write: 7 for a song event, 17 for external content. */
export const likeKind = t => (t?.type === "track" ? REACTION_KIND : EXTERNAL_REACTION_KIND)

/** Comments, replies, notes and likes. A reply to a comment names the item only in its uppercase root tag. */
export function commentFilters(t, limit = 500) {
  return [
    { kinds: [...(readsNotes(t) ? [NOTE_KIND] : []), COMMENT_KIND, REACTION_KIND, EXTERNAL_REACTION_KIND], [`#${t.tagName}`]: [t.value], limit },
    { kinds: [COMMENT_KIND], [`#${t.tagName.toUpperCase()}`]: [t.value], limit },
  ]
}

const valueTag = (t, name, relayHint) => (t.type === "track"
  ? (relayHint ? [name, t.value, relayHint] : [name, t.value])
  : (t.hint ? [name, t.value, t.hint] : [name, t.value]))

/** NIP-22 tags for a comment on the item, or a reply to `parent` ({ id, pubkey, kind }). */
export function commentTags(t, parent = null, relayHint = "") {
  const tags = [valueTag(t, t.tagName.toUpperCase(), relayHint), ["K", t.kindValue]]
  if (t.author) tags.push(["P", t.author])
  if (parent) tags.push(["e", parent.id, relayHint, parent.pubkey], ["k", String(parent.kind)], ["p", parent.pubkey])
  else { tags.push(valueTag(t, t.tagName, relayHint), ["k", t.kindValue]); if (t.author) tags.push(["p", t.author]) }
  return tags
}

/** NIP-25 tags for a like: `a`/`p`/`k` on a song (kind 7), `i`/`k` on a podcast item (kind 17). */
export function likeTags(t, relayHint = "") {
  const tags = [valueTag(t, t.tagName, relayHint)]
  if (t.author) tags.push(["p", t.author])
  tags.push(["k", t.kindValue])
  return tags
}

// The boost-bot rule (iPhone PodcastSpamFilter, Android AudioSpamRules): bot clients, junk `r` hosts.
const BOT_CLIENTS = new Set(["boostmebitch", "boostmebuddy", "boostrbot", "bullishboosts", "onlyboosts", "localbitcoiners"])
const JUNK_HOSTS = new Set(["example.com", "www.example.com", "localhost"])
export const isBotClient = c => { const k = String(c).toLowerCase().replace(/[^\p{L}\p{N}]/gu, ""); return BOT_CLIENTS.has(k) || k.includes("boost") }
const isJunkUrl = s => { try { return JUNK_HOSTS.has(new URL(String(s).trim()).hostname.toLowerCase()) } catch { return true } }
/** Whether a note is bot output rather than a person's words. */
export function isBoostSpam(ev) {
  const client = (ev.tags ?? []).find(x => x[0] === "client" && x[1])?.[1]
  if (client && isBotClient(client)) return true
  const rs = (ev.tags ?? []).filter(x => x[0] === "r" && x[1]).map(x => x[1])
  return rs.length > 0 && rs.every(isJunkUrl)
}

/** Sorts relay answers into likes and comments for `t`, as Apple's AudioComments.tally. `web`: gateWeb's.
 *  -> { likers: Set, comments: [newest first], replies: Map id -> [oldest first], count } */
export function tallyComments(events, t, web, now = Math.floor(Date.now() / 1000)) {
  const names = (name, tags) => (tags ?? []).some(x => x[0] === name && x[1] === t.value)
  const lower = t.tagName, upper = lower.toUpperCase(), latest = now + MAX_FUTURE_SKEW
  const likers = new Set(), seen = new Set(), found = []
  for (const e of events) {
    if (!e || seen.has(e.id) || e.created_at > latest) continue
    seen.add(e.id)
    const v = judge(noteSubject(e), web, { reach: "webAndHop3" })
    if (v !== "inside" && v !== "loose") continue
    if (isBoostSpam(e)) continue
    const text = String(e.content ?? "").trim(), pk = String(e.pubkey).toLowerCase()
    if (e.kind === REACTION_KIND || e.kind === EXTERNAL_REACTION_KIND) {
      if (names(lower, e.tags) && e.content !== "-") likers.add(pk)
    } else if (e.kind === COMMENT_KIND) {
      if (!(names(upper, e.tags) || names(lower, e.tags)) || !text) continue
      const parent = names(lower, e.tags) ? null : e.tags.find(x => x[0] === "e" && x[1])?.[1] ?? null
      found.push({ id: e.id, pubkey: pk, kind: e.kind, content: text, createdAt: e.created_at, parentId: parent })
    } else if (e.kind === NOTE_KIND && readsNotes(t)) {
      if (!names(lower, e.tags) || !text) continue
      const es = e.tags.filter(x => x[0] === "e" && x[1] && x[3] !== "mention")
      const parent = (es.find(x => x[3] === "reply") ?? es.at(-1))?.[1] ?? null
      found.push({ id: e.id, pubkey: pk, kind: e.kind, content: text, createdAt: e.created_at, parentId: parent })
    }
  }
  // A reply whose parent we don't have shows on its own rather than vanishing.
  const ids = new Set(found.map(c => c.id)), top = [], replies = new Map()
  for (const c of found) {
    if (c.parentId && c.parentId !== c.id && ids.has(c.parentId)) { if (!replies.has(c.parentId)) replies.set(c.parentId, []); replies.get(c.parentId).push(c) }
    else top.push(c)
  }
  top.sort((a, b) => b.createdAt - a.createdAt || (a.id < b.id ? 1 : -1))
  for (const list of replies.values()) list.sort((a, b) => a.createdAt - b.createdAt || (a.id < b.id ? -1 : 1))
  const comments = top.slice(0, MAX_SHOWN)
  return { likers, comments, replies, count: comments.length + [...replies.values()].reduce((n, l) => n + l.length, 0) }
}

/** The relays to ask: your read relays, plus a song author's own write relays. `query` is for tests. */
export async function loadCommentEvents(t, { readRelays = [], authorRelays = [], query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const relays = uniq([...readRelays, ...authorRelays])
  const got = await Promise.all(commentFilters(t).map(f => Promise.resolve(query(relays, f, { maxWait: 8000 })).catch(() => [])))
  return got.flat()
}

/** A like as an unsigned event (publishAction signs it). Literal kinds: a like is never anything but a reaction. */
export const likeTemplate = (t, content = "+") => ({
  kind: likeKind(t) === REACTION_KIND ? 7 : 17, content, tags: likeTags(t), created_at: Math.floor(Date.now() / 1000),
})
/** A comment or reply as an unsigned event. */
export const commentTemplate = (t, text, parent = null) => ({ kind: 1111, content: String(text).trim(), tags: commentTags(t, parent), created_at: Math.floor(Date.now() / 1000) })

/** The player's item, when comments can point at it: a Nostr song's address or an episode's guid. */
export function playerTarget(item) {
  const s = item?.source
  if (s?.kind === "nostrTrack") return trackTarget(s.id)
  if (s?.kind === "episode") return podcastTarget("episode", s.id, item.pageUrl ?? null)
  return null
}
