// The Podcasts page's search, shelves and caps (Podcasts page plan 2026-12-01, Music-style shelves by
// NV_PODCASTS_MUSIC_STYLE_2026_12_01.md; iPhone PodcastsPageModel.swift, Android PodcastsPageModel.kt). Pure, so node
// tests pin the same cases as the apps. The shelves are the order: no Show or Sort choice.
//
// Search filters only what the app already has (your shows and shows people share): no directory, no proxy.
// A row: { key, people: { pubkeys, ring: "web" | "circle", latest } } plus whatever the page draws.

/** How many rows a section shows before "Show all": a shelf's covers, and New episodes' list rows. */
export const CAPS = Object.freeze({ newEpisodes: 5, shelf: 12 })

const norm = s => String(s ?? "").toLocaleLowerCase().normalize("NFKD").replace(/[̀-ͯ]/g, "")

/** True when every word of `query` is in one of `fields` (title, author, host…), ignoring case and accents. */
export function matchesQuery(query, fields) {
  const words = norm(query).trim().split(/\s+/).filter(Boolean)
  if (!words.length) return true
  const hay = (fields ?? []).map(norm)
  return words.every(w => hay.some(f => f.includes(w)))
}

const RANK = { circle: 0, web: 1 }
/** Today's order (podcast-discovery-index.js ranked): your web first, then more people, then newest. */
export const mostShared = (a, b) => RANK[b.people.ring] - RANK[a.people.ring] || b.people.pubkeys.length - a.people.pubkeys.length || b.people.latest - a.people.latest

/** Two lists already in Most shared order as one, each keeping its own order (so the rationing stays). */
export function mergeRanked(a, b) {
  const out = []
  let i = 0, j = 0
  while (i < a.length && j < b.length) out.push(mostShared(a[i], b[j]) <= 0 ? a[i++] : b[j++])
  return out.concat(a.slice(i), b.slice(j))
}

/** Rows split by ring: "Shared by your follows" (web) and "New shows to try" (circle). */
export const byRing = rows => ({ follows: rows.filter(r => r.people.ring === "web"), hop2: rows.filter(r => r.people.ring === "circle") })

/** The rows a section shows: the first `cap`, or all of them. */
export function capped(list, cap, open) {
  return { shown: open ? list : list.slice(0, cap), more: list.length > cap }
}

/** New episodes across your shows: newest first, one per play key. items: [{ playKey, published }] */
export function newestEpisodes(items) {
  const seen = new Set()
  return [...items]
    .map((e, i) => [e, i])
    .sort(([a, i], [b, j]) => (b.published ?? 0) - (a.published ?? 0) || i - j)
    .map(([e]) => e)
    .filter(e => !seen.has(e.playKey) && seen.add(e.playKey))
}

/** The rows a shelf may draw: a feed this browser couldn't load is dropped, since a blank cover reads as broken. */
export const loadable = rows => rows.filter(r => !r.failed)

/** The newest episodes of your follows' Nostr shows (ring web), `perShow` each, for New episodes. shows: discovery's. */
export const followsNostrEpisodes = (shows, perShow = 3) =>
  (shows ?? []).filter(s => s.people?.ring === "web").flatMap(s => (s.episodes ?? []).slice(0, perShow).map(e => ({ ep: e, show: s })))
