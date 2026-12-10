// Starred feeds (Logen 2026-12-09, Tod 5fe42bf5): the picker had too many feeds and ran off the top. It now lists at most
// ten starred feeds (six until Logen 2026-12-10, fa5006a0), then "More feeds", which opens every feed; any feed, By
// person too, can be starred or unstarred there. Following is the home feed, so it stays starred.
// Twins: Apple (Tom) and Android (Tao), same defaults and wording.
//
// Stars are kept in Edit Feeds' saved menu (net/feeds.js "nv-feed-menu") as `starred`. A menu saved before stars
// (someone who showed, hid or moved feeds) keeps its first ten shown feeds; nothing saved means the defaults.

import { menuOrder } from "./feeds.js"

export const MAX_STARRED = 10
export const DEFAULT_STARRED = ["following", "discovery", "popular", "media", "reels", "live"]
export const MORE_FEEDS = "More feeds"
const HOME = "following"

/** The starred feed ids, in the menu's order, at most ten, Following always one of them. `menu`: { order, hidden, starred }. */
export function starredIds(feeds, menu = {}) {
  const defaults = feeds.map(f => f.id)
  const order = menuOrder(menu.order ?? [], defaults)
  const hidden = menu.hidden ?? []
  const legacy = !Array.isArray(menu.starred) && ((menu.order ?? []).length > 0 || hidden.length > 0)
  const wanted = Array.isArray(menu.starred) ? new Set(menu.starred)
    : legacy ? new Set(order.filter(id => id === HOME || !hidden.includes(id)))
    : new Set(DEFAULT_STARRED)
  if (defaults.includes(HOME)) wanted.add(HOME)
  // Over ten (an old menu that showed more): the first ten in the menu's order, Following kept.
  const picked = order.filter(id => wanted.has(id))
  const keep = picked.slice(0, MAX_STARRED)
  if (picked.includes(HOME) && !keep.includes(HOME)) keep.splice(MAX_STARRED - 1, 1, HOME)
  return order.filter(id => keep.includes(id))
}

/** Whether `id` is starred. */
export const isStarred = (feeds, menu, id) => starredIds(feeds, menu).includes(id)

/**
 * The menu with `id` starred or unstarred, the stars written out (so later default changes don't move them). null when
 * nothing changes: Following can't be unstarred, and an eleventh star is refused (the sheet says ten is the most).
 */
export function toggleStar(feeds, menu, id) {
  const now = starredIds(feeds, menu)
  if (!feeds.some(f => f.id === id)) return null
  if (now.includes(id)) {
    if (id === HOME) return null
    return { ...menu, hidden: [], starred: now.filter(s => s !== id) }
  }
  if (now.length >= MAX_STARRED) return null
  return { ...menu, hidden: [], starred: [...now, id] }
}

/** Whether the stars are the defaults (nothing to save for them). */
export const defaultStars = (feeds, menu) => {
  const now = starredIds(feeds, menu), want = starredIds(feeds, {})
  return now.length === want.length && now.every(id => want.includes(id))
}

/** The dock's More feeds row opens #/feed?feeds=more; whether `hash` asks for it. */
export const MORE_FEEDS_HREF = "#/feed?feeds=more"
export const moreFeedsLink = (hash = "") => {
  const i = hash.indexOf("?")
  return i >= 0 && new URLSearchParams(hash.slice(i + 1)).get("feeds") === "more"
}
