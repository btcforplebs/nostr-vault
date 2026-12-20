// The By person feed (Logen 2026-12-09 "add it", user feedback: "sort posts by author, like Jumble, Fevela and
// Hallway"): the people you follow who posted this week, newest activity first, each with how many notes they posted
// since you last opened them here and a line of the latest. Someone already read stays listed with a count of 0, so you
// can go back to them (user feedback f278dac8, Logen 2026-12-11), as on Apple and Android. Tapping one shows only their notes and marks them seen.
// Read from Haven /feed only, the Following feed's store (net/sync.js): the same reads and relays fill it (Following's
// sync and live watch), so this feed adds no relay and no fetch of its own. Last seen is kept on this browser, per
// account, per person, and never synced. The Apple and Android twins use the same rules (the constants below).
import { verifyEvent } from "nostr-tools/pure"
export const WINDOW = 7 * 24 * 3600 // seconds back a note counts as new when you've never opened that person here
export const KINDS = [1, 30023] // notes and articles; replies aren't counted (Catch Up's rule)
// Reposts (6, and 16 for anything else) count as the reposter's while the feed's Reposts switch is on (issue #3977), as
// on Apple and Android: a repost event's pubkey is the person who reposted, so it sits under them.
export const REPOST_KINDS = [6, 16]
/** `hide`: the screen's block and mute check (blocks.js isBlockedNote), so a follow's repost of a blocked person's note,
 *  or one whose inner note has a muted word, never lists, previews or opens (Tron #3983 must-fix). Passed in, so this
 *  file stays free of the block list's relay code (the Reader napplet imports it). */
const NONE_HIDDEN = () => false
/** The note a repost embeds, only when its signature checks (thread.js verifiedCopy's rule), else null. */
function signedInner(ev) {
  try {
    const { id, pubkey, created_at, kind, tags, content, sig } = JSON.parse(ev.content || "null") ?? {}
    const copy = { id, pubkey, created_at, kind, tags, content, sig }
    return verifyEvent(copy) ? copy : null
  } catch { return null }
}
/** The kinds read with the Reposts switch on or off. */
export const kindsFor = reposts => (reposts ? [...KINDS, ...REPOST_KINDS] : KINDS)
export const READ_LIMIT = 2000 // most notes one list reads from /feed
export const PERSON_PAGE = 100 // one person's notes per page
export const PREVIEW_CHARS = 140
const KEY = "nv-by-person"
const HEX = /^[0-9a-f]{64}$/

/** A reply, as haven-go isReplyNote reads one: any `e` tag not marked "mention" (net/catchup.js isReplyNote). */
const isReply = ev => (ev.tags ?? []).some(t => t[0] === "e" && t.length >= 2 && !(t.length >= 4 && t[3] === "mention"))
/** Whether a note counts: a note that isn't a reply, an article, or (with `reposts`) a repost. */
export const counts = (ev, reposts = false) => !!ev && kindsFor(reposts).includes(ev.kind) && !(ev.kind === 1 && isReply(ev))

const readAll = storage => {
  try { const v = JSON.parse(storage?.getItem(KEY) ?? "null"); return v && typeof v === "object" && !Array.isArray(v) ? v : {} } catch { return {} }
}

/** This account's last-seen times on this browser: { pubkey: unix seconds }. Junk is dropped. */
export function loadSeen(me, storage = globalThis.localStorage) {
  const v = me ? readAll(storage)[me] : null
  const out = {}
  if (v && typeof v === "object") for (const [pk, at] of Object.entries(v)) if (HEX.test(pk) && Number.isInteger(at) && at > 0) out[pk] = at
  return out
}

/** Marks `pk` seen at `at` (seconds). Entries older than the window say nothing the window doesn't, so they go. */
export function markSeen(me, pk, at, storage = globalThis.localStorage, now = Math.floor(Date.now() / 1000)) {
  if (!me || !HEX.test(pk ?? "") || !Number.isInteger(at)) return
  const all = readAll(storage), mine = loadSeen(me, storage)
  mine[pk] = Math.max(mine[pk] ?? 0, at)
  for (const [k, t] of Object.entries(mine)) if (t < now - WINDOW) delete mine[k]
  all[me] = mine
  try { storage?.setItem(KEY, JSON.stringify(all)) } catch {}
}

/** When `pk`'s new notes start: after their last seen, and inside the window. */
export const newSince = (seen, pk, now) => Math.max(seen[pk] ?? 0, now - WINDOW)

/**
 * The list: one row per followed person with a counted note in the window, { pubkey, count, latest }, newest latest
 * first (ties on pubkey so the order is total). `count` is the notes after their last seen: 0 once read, and the row
 * stays. Notes dated more than 10 minutes ahead are skipped, as Catch Up does.
 */
export function personRows(events, follows, seen = {}, now = Math.floor(Date.now() / 1000), { reposts = false, hide = NONE_HIDDEN } = {}) {
  const wanted = new Set(follows), rows = new Map(), ids = new Set()
  for (const ev of events ?? []) {
    if (!ev || !wanted.has(ev.pubkey) || !counts(ev, reposts) || hide(ev) || ids.has(ev.id) || ev.created_at > now + 600) continue
    if (ev.created_at <= now - WINDOW) continue
    ids.add(ev.id)
    const fresh = ev.created_at > newSince(seen, ev.pubkey, now) ? 1 : 0
    const r = rows.get(ev.pubkey)
    if (!r) rows.set(ev.pubkey, { pubkey: ev.pubkey, count: fresh, latest: ev })
    else { r.count += fresh; if (ev.created_at > r.latest.created_at) r.latest = ev }
  }
  return [...rows.values()].sort((a, b) => b.latest.created_at - a.latest.created_at || (a.pubkey < b.pubkey ? -1 : 1))
}

/** The latest note's one-line preview: its title for an article, else its text with links and nostr: refs shortened. A
 *  repost says so, with the reposted note's text when it carries it. */
export function preview(ev) {
  if (REPOST_KINDS.includes(ev?.kind)) {
    // Only a signed copy lends its words, as the block and mute gate reads it (web-gate.js noteSubject): unsigned
    // text in a repost is anyone's, and the mute list never saw it.
    const inner = signedInner(ev)
    const text = inner ? preview(inner) : ""
    return text ? "Reposted: " + text : "Reposted a note"
  }
  const title = ev?.kind === 30023 ? (ev.tags ?? []).find(t => t[0] === "title")?.[1] : ""
  const s = String(title || ev?.content || "")
    .replace(/nostr:(npub|nprofile|note|nevent|naddr)1[02-9ac-hj-np-z]+/g, "…")
    .replace(/https?:\/\/\S+/g, m => (/\.(jpe?g|png|gif|webp|avif)(\?\S*)?$/i.test(m) ? "📷" : /\.(mp4|mov|webm|m4v)(\?\S*)?$/i.test(m) ? "🎬" : "🔗"))
    .replace(/\s+/g, " ").trim()
  return s.length > PREVIEW_CHARS ? s.slice(0, PREVIEW_CHARS - 1).trimEnd() + "…" : s
}

/** The follows' counted notes from Haven /feed inside the window: one read. */
export async function readByPerson(vault, follows, now = Math.floor(Date.now() / 1000), { reposts = false } = {}) {
  const authors = [...new Set(follows ?? [])].filter(pk => HEX.test(pk))
  if (!authors.length || !vault?.feed) return []
  return vault.feed.query({ kinds: kindsFor(reposts), authors, since: now - WINDOW, limit: READ_LIMIT })
}

/** One person's notes from Haven /feed, newest first (the same kinds; replies left out unless `replies`: Threaded View
 *  draws their replies under the start of each thread, as Following does). */
export async function readPerson(vault, pk, { until, limit = PERSON_PAGE, replies = false, reposts = false, hide = NONE_HIDDEN } = {}) {
  if (!HEX.test(pk ?? "") || !vault?.feed) return []
  const kinds = kindsFor(reposts)
  const evs = await vault.feed.query({ kinds, authors: [pk], limit, ...(until ? { until } : {}) })
  return evs.filter(ev => (replies ? kinds.includes(ev?.kind) : counts(ev, reposts)) && !hide(ev)).sort((a, b) => b.created_at - a.created_at)
}
