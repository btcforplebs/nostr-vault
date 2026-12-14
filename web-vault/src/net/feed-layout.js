// The Feed's two layouts, as on the iPhone (FeedLayoutMode, FeedView+Layout, FeedThreadGrouping): full cards
// (expanded) or whole conversations (threaded). One setting per feed, toggled by one button; kept in this browser.
// Compact View is gone (Logen, 2026-11-11): a saved "condensed" reads as expanded.
import { threadRefs } from "./thread.js"

export const LAYOUTS = ["expanded", "threaded"]
export const LAYOUT_NAME = { expanded: "Expanded View", threaded: "Threaded View" }
/** Indentation stops here; deeper replies keep their order and share the last rail. */
export const MAX_DEPTH = 4
/** Replies a folded thread card shows: the newest ones, since a reply is what lifted the thread. */
export const COLLAPSED_REPLIES = 3

/** Feeds of note rows. Media, the readers (Articles, Live…) and grids cannot thread, so they stay expanded, no button. */
export const hasLayouts = mode => ["following", "discovery", "global", "popular", "hashtag"].includes(mode)
/** The iPhone's default for a new install: every timeline feed opens in Threaded View (HavenConfig.feedLayoutModes,
 *  Logen 2026-10-08). A layout picked in this browser is kept. */
const DEFAULTS = { following: "threaded", discovery: "threaded", hashtag: "threaded", global: "threaded", popular: "threaded" }

/** The other layout: the button toggles expanded and threaded. */
export const nextLayout = layout => layout === "threaded" ? "expanded" : "threaded"

const KEY = "nv:feed-layouts"
const LEGACY_CONDENSED = "condensed"
const readSaved = storage => {
  try { return JSON.parse(storage?.getItem(KEY) ?? "{}") ?? {} } catch { return {} }
}
/** The layout picked for `mode`, or its default. A saved Compact View is expanded now. */
export function loadLayout(mode, storage = globalThis.localStorage) {
  const saved = readSaved(storage)[mode]
  if (saved === LEGACY_CONDENSED) return "expanded"
  return LAYOUTS.includes(saved) ? saved : DEFAULTS[mode] ?? "expanded"
}
export function saveLayout(mode, layout, storage = globalThis.localStorage) {
  const saved = readSaved(storage)
  try { storage?.setItem(KEY, JSON.stringify({ ...saved, [mode]: layout })) } catch {}
}
/** Rewrites saved "condensed" feeds to "expanded", once. True when it did, so the caller turns Replies off with them
 *  (expanded starts with replies off). */
export function migrateCondensedLayouts(storage = globalThis.localStorage) {
  const saved = readSaved(storage)
  if (!Object.values(saved).includes(LEGACY_CONDENSED)) return false
  const next = Object.fromEntries(Object.entries(saved).map(([k, v]) => [k, v === LEGACY_CONDENSED ? "expanded" : v]))
  try { storage?.setItem(KEY, JSON.stringify(next)) } catch {}
  return true
}

/** The note a kind 1 (NIP-10) or a note comment (NIP-22 `e`) answers, or null. Reposts and the rest answer nothing. */
const parentOf = ev => threadRefs(ev).parent
/** The root a reply's tags name: NIP-10's "root" marker, or a comment's `E` tag. */
const taggedRoot = ev => ev?.kind === 1 ? (ev.tags ?? []).find(t => t[0] === "e" && t[3] === "root")?.[1] ?? null : ev?.kind === 1111 ? threadRefs(ev).root : null

/**
 * Arrange a newest-first feed into threads (FeedThreadGrouping.build): each note under the topmost ancestor that is
 * here (or that `resolve` can supply), else the root its NIP-10 tag names, so sibling branches stay together.
 * -> [{ rootId, root (null until fetched), entries: [{ note, depth }], latest }], by latest activity newest first,
 * or in the order roots first appear when `keepFeedOrder` (Popular is ranked, and a reply must not reshuffle it).
 */
export function buildThreads(notes, { keepFeedOrder = false, resolve = () => null } = {}) {
  const pool = new Map()
  for (const n of notes) pool.set(n.id, n)
  for (const n of notes) {
    let id = parentOf(n), hops = 0
    while (id && !pool.has(id) && hops++ < 64) {
      const found = resolve(id)
      if (!found) break
      pool.set(id, found)
      id = parentOf(found)
    }
  }
  const rootCache = new Map()
  const rootIdOf = note => {
    if (rootCache.has(note.id)) return rootCache.get(note.id)
    const chain = []
    let cur = note, hops = 0, root
    for (;;) {
      const pid = parentOf(cur)
      if (!pid || hops++ >= 64) { root = cur.id; break }
      chain.push(cur.id)
      const parent = pool.get(pid)
      if (!parent) { root = taggedRoot(cur) ?? pid; break }
      cur = parent
    }
    for (const id of [...chain, note.id]) rootCache.set(id, root)
    return root
  }
  const order = [], groups = new Map()
  const add = (note, root) => {
    if (!groups.has(root)) { groups.set(root, new Map()); order.push(root) }
    groups.get(root).set(note.id, note)
  }
  for (const n of notes) {
    const root = rootIdOf(n)
    add(n, root)
    let id = parentOf(n), hops = 0
    while (id && pool.has(id) && hops++ < 64) { add(pool.get(id), root); id = parentOf(pool.get(id)) }
    if (!pool.has(root)) { const found = resolve(root); if (found) pool.set(root, found) }
    if (pool.has(root)) add(pool.get(root), root)
  }
  const threads = order.map(rootId => {
    const members = [...groups.get(rootId).values()]
    return { rootId, root: groups.get(rootId).get(rootId) ?? null, entries: flatten(members, rootId), latest: Math.max(...members.map(m => m.created_at)) }
  })
  if (keepFeedOrder) return threads
  return threads.map((t, i) => [t, i]).sort((a, b) => b[0].latest - a[0].latest || a[1] - b[1]).map(([t]) => t)
}

/** Depth-first from the root, oldest sibling first. A note whose parent isn't in the group hangs off the root, sorted
 *  by time in with the root's own replies (as note detail reads), not after the root's whole tree. */
function flatten(members, rootId) {
  const byId = new Map(members.map(m => [m.id, m]))
  const children = new Map()
  const under = pid => { if (!children.has(pid)) children.set(pid, []); return children.get(pid) }
  for (const m of members) {
    if (m.id === rootId) continue
    const pid = parentOf(m)
    under(pid && byId.has(pid) && pid !== m.id ? pid : rootId).push(m)
  }
  const byTime = (a, b) => a.created_at - b.created_at
  for (const list of children.values()) list.sort(byTime)
  const out = [], seen = new Set()
  const visit = (note, depth) => {
    if (seen.has(note.id)) return
    seen.add(note.id)
    out.push({ note, depth: Math.min(depth, MAX_DEPTH) })
    for (const c of children.get(note.id) ?? []) visit(c, depth + 1)
  }
  if (byId.has(rootId)) visit(byId.get(rootId), 0)
  else for (const t of children.get(rootId) ?? []) visit(t, 1)
  // A reply loop never reaches the root: draw what is left off the root, oldest first.
  for (const m of [...members].sort(byTime)) if (m.id !== rootId) visit(m, 1)
  return out
}

/** The replies under the root, in reading order. */
export const repliesOf = thread => thread.entries.filter(e => e.note.id !== thread.rootId)

/** The `limit` newest replies plus the chain of replies each one answers, kept in reading order
 *  (FeedThread.latestReplies), so a picked reply never shows without its parent. */
export function latestReplies(thread, limit) {
  const all = repliesOf(thread)
  if (all.length <= limit) return all
  const newest = all.map((e, i) => [e, i]).sort((a, b) => b[0].note.created_at - a[0].note.created_at || b[1] - a[1]).slice(0, limit).map(([e]) => e.note.id)
  const inCard = new Map(all.map(e => [e.note.id, e.note]))
  const keep = new Set()
  for (let id of newest) {
    for (let hops = 0; id && inCard.has(id) && !keep.has(id) && hops < 64; hops++) { keep.add(id); id = parentOf(inCard.get(id)) }
  }
  return all.filter(e => keep.has(e.note.id))
}

/** Parents the card's replies name that it doesn't have (not the root, which the card fetches on its own): fetch
 *  them the way the root is, so a reply sits under its parent instead of off the root. */
export function missingParents(thread) {
  const have = new Set(thread.entries.map(e => e.note.id))
  const out = new Set()
  for (const e of thread.entries) {
    const pid = parentOf(e.note)
    if (pid && pid !== thread.rootId && !have.has(pid)) out.add(pid)
  }
  return [...out]
}
