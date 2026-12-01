// The Podcasts page's search, sections, caps and sorts (Podcasts page plan 2026-12-01; iPhone PodcastsPageModel.swift,
// Android PodcastsPageModel.kt). Pure, so node tests pin the same cases as the apps.
//
// Search filters only what the app already has (your shows and shows people share): no directory, no proxy.
// A row: { key, people: { pubkeys, ring: "web" | "circle", latest } } plus whatever the page draws.

/** How many rows a section shows before "Show all". */
export const CAPS = Object.freeze({ newEpisodes: 5, follows: 8, hop2: 5, mentioned: 3 })

/** Which sections the Show choice keeps. */
export function sectionsFor(show) {
  const all = show === "all"
  return {
    mine: all || show === "mine", newEpisodes: all || show === "mine",
    follows: all || show === "follows", hop2: all || show === "hop2", mentioned: all,
  }
}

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

/** Rows split by ring: your follows (and you) and Hop 2. */
export const byRing = rows => ({ follows: rows.filter(r => r.people.ring === "web"), hop2: rows.filter(r => r.people.ring === "circle") })

/**
 * Rows in the chosen order. The input is in Most shared order.
 * - recent: newest share first (people.latest), no fetch;
 * - newest: rows whose newest episode is known (`newestOf(row)`, unix s) first, newest first; rows not loaded yet keep
 *   their Most shared order underneath (fetching every feed costs too much, plan §2).
 */
export function sortRows(rows, sort, newestOf = () => null) {
  const at = rows.map((r, i) => [r, i])
  if (sort === "recent") return at.sort(([a, i], [b, j]) => (b.people?.latest ?? 0) - (a.people?.latest ?? 0) || i - j).map(([r]) => r)
  if (sort === "newest") {
    const n = new Map(rows.map(r => [r, newestOf(r)]))
    const known = r => Number.isFinite(n.get(r)) && n.get(r) > 0
    return at.sort(([a, i], [b, j]) => (known(b) - known(a)) || (known(a) ? n.get(b) - n.get(a) : 0) || i - j).map(([r]) => r)
  }
  return rows
}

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
