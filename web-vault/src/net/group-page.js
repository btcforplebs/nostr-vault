// What a group's page shows (screens/groups/GroupPage.jsx), picked from what its relay sent. Pure, for tests. Apple
// twin: Models/Groups/GroupPage.swift.
// - A private group you're not in is its public details only (isLocked).
// - Activity, photos and links come from messages the chat would show as they are (group-web-fold.js): someone outside
//   your web waits behind Reveal, and someone blocked or muted isn't on the page at all.
import { FOLDS, foldContents, foldLabel, imetaTypes } from "./group-web-fold.js"
import { hasFilePart } from "./dm-file.js"
import { postGroupLink } from "./group-link.js"
import { groupKey } from "./group-ref.js"
import { mediaType } from "./media.js"
import { meshAway, meshHost } from "./mesh-host.js"

export const ACTIVITY_ROWS = 3, MEDIA_CELLS = 6, LINK_ROWS = 3, FOLLOW_ROWS = 3

// ---- Addresses ----
// "#/group/<key>" is the chat (or the page, for a group you're not in). "#/group/<key>/about", the key's own part
// escaped, is the page of a group you're in. An id never has a "/" (group-ref.js isValidGroupId), so the two can't mix.

const ABOUT = "/about"
/** A group's page, whether you're in it or not. */
export const groupAboutHash = ref => `#/group/${encodeURIComponent(groupKey(ref) + ABOUT)}`
/** The address's key -> { ref: { relay, id }, about }, or null when it isn't a group's. */
export function placeOfKey(key) {
  const s = String(key ?? ""), about = s.endsWith(ABOUT), k = about ? s.slice(0, -ABOUT.length) : s
  const i = k.lastIndexOf("'")
  return i > 0 ? { ref: { relay: k.slice(0, i), id: k.slice(i + 1) }, about } : null
}

// ---- What you may see ----

/** Only the public details: a private group you haven't joined. */
export const isLocked = (inGroup, info) => !inGroup && !!info?.isPrivate
/** Whether the page itself reads the chat: a group you haven't joined, once its details say it isn't private. (One
 *  you're in is read already.) */
export const readsChat = (inGroup, info) => !inGroup && !!info && !info.isPrivate

// ---- Messages ----

const LINK = /https?:\/\/[^\s<>"]+/gi
const BLOB = /\/[0-9a-f]{64}$/i
const pathOf = url => { try { return new URL(url).pathname } catch { return "" } }

/** A message taken apart: { media: [{ url, type }], links: [url] }. A locked file is neither, nor is a bare blob link
 *  nobody has named, a .fips link (net/mesh-host.js) or a link to a group in this app. */
export function messageParts(m) {
  const types = imetaTypes(m?.tags), media = new Map(), links = new Set()
  for (const raw of String(m?.text ?? "").match(LINK) ?? []) {
    const url = raw.replace(/[.,;:!?)\]]+$/, "")
    if (meshAway(url) || hasFilePart(url)) continue
    const type = types.get(url) || mediaType(url)
    if (type) media.set(url, type)
    else if (!meshHost(url) && !BLOB.test(pathOf(url)) && pathOf(url) && !postGroupLink(url)) links.add(url)
  }
  for (const [url, type] of types) if (type && /^https:\/\//i.test(url) && !meshAway(url)) media.set(url, type)
  return { media: [...media].map(([url, type]) => ({ url, type })), links: [...links] }
}

/** `messages` oldest first, as the chat keeps them. -> { rows: the newest that show, held: newer ones from outside your
 *  web }, both newest first. */
export function pageActivity(messages, foldOf, limit = ACTIVITY_ROWS) {
  const rows = [], held = []
  for (let i = messages.length - 1; i >= 0 && rows.length < limit; i--) {
    const fold = foldOf(messages[i])
    if (fold === FOLDS.shown) rows.push(messages[i])
    else if (fold === FOLDS.outside) held.push(messages[i])
  }
  return { rows, held }
}

/** "Photo and message from outside your web", or "4 messages from outside your web". */
export const heldLabel = held => held.length === 1
  ? foldLabel(FOLDS.outside, foldContents(held[0].text, held[0].tags)) : `${held.length} messages from outside your web`

/** Every photo and video in `shown` (oldest first), newest first, each once: { url, type, m }. */
export function pageMedia(shown) {
  const seen = new Set(), out = []
  for (const m of [...shown].reverse()) for (const x of messageParts(m).media) if (!seen.has(x.url)) { seen.add(x.url); out.push({ ...x, m }) }
  return out
}

/** The newest web links in `shown`, each once (its newest post): { url, m }. */
export function pageLinks(shown, limit = LINK_ROWS) {
  const seen = new Set(), out = []
  for (const m of [...shown].reverse()) for (const url of messageParts(m).links) {
    if (seen.has(url)) continue
    seen.add(url); out.push({ url, m })
    if (out.length === limit) return out
  }
  return out
}

/** A link as its row writes it: no scheme, no "www.", no closing slash. */
export const shortLink = url => String(url).replace(/^https?:\/\//i, "").replace(/^www\./i, "").replace(/\/$/, "")

/** How many messages from others came after `seen`, for "3 new" on Open chat. */
export const newCount = (messages, seen) => Number.isFinite(seen) ? (messages ?? []).filter(m => !m.mine && m.at > seen).length : 0

// ---- People ----

/** Admins first, then members you follow (in your follow list's order), then everyone else; each person once.
 *  -> { admins, follows, others: [{ pubkey, roles }], count } */
export function pagePeople(st, follows = []) {
  const once = list => [...new Map((list ?? []).map(m => [m.pubkey, { pubkey: m.pubkey, roles: m.roles ?? [] }])).values()]
  const admins = once(st?.admins), adminKeys = new Set(admins.map(a => a.pubkey))
  const rest = new Map(once(st?.members).filter(m => !adminKeys.has(m.pubkey)).map(m => [m.pubkey, m]))
  const followed = [...new Set(follows)].filter(pk => rest.has(pk)).map(pk => rest.get(pk))
  for (const m of followed) rest.delete(m.pubkey)
  return { admins, follows: followed, others: [...rest.values()], count: admins.length + followed.length + rest.size }
}

/** Members admins first with their roles, then everyone else, for the tree of who invited whom. null: hidden by the
 *  relay. */
export function memberRows(st) {
  if (!st?.members) return null
  const admins = new Map((st.admins ?? []).map(a => [a.pubkey, a.roles]))
  const rows = st.members.map(m => ({ pubkey: m.pubkey, roles: admins.get(m.pubkey) ?? [] }))
  return [...rows.filter(r => r.roles.length), ...rows.filter(r => !r.roles.length)]
}

export const roleOf = m => m.roles.length ? m.roles.join(", ") : "admin"

/** "Ann, who you follow, is in it", "Ann, Bo and 3 more you follow are in it". `names`: the first two. */
export function followsLine(names, total) {
  if (total === 1 && names.length === 1) return `${names[0]}, who you follow, is in it`
  if (total === 2 && names.length === 2) return `${names[0]} and ${names[1]}, who you follow, are in it`
  if (total > 2 && names.length === 2) return `${names[0]}, ${names[1]} and ${total - 2} more you follow are in it`
  return `${total} people you follow are in it`
}

// ---- Joining ----

/** The buttons for someone not in the group: Join for an open one; Join with code and Request for an invite-only one
 *  (or one whose details the relay hides); the waiting request instead once one is in. */
export function joinActions({ info, loading = false, requested = false, canSign = true }) {
  if (requested) return { waiting: true }
  if (!canSign) return { readOnly: true }
  if (loading) return { loading: true }
  return info && !info.isClosed ? { join: true } : { code: true, request: true }
}
