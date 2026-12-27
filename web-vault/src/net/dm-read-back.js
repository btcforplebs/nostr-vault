// One relay's messages back to a date, a page at a time. A relay answers with at most `limit` events, or its own lower
// cap, newest first: someone away for longer than that got the newest ones, and the ones between those and what they
// already had were never asked for. A read cut short leaves a gap, kept here until it is read (dm-older.js).

/** An answer this long may have been cut by the relay's own cap. */
export const MAYBE_CUT = 50
/** At most this many pages in one look (10,000 messages at 500). */
export const BACK_PAGES = 20

/** Asks `ask(filter)` (-> events, `short: true` on them when the relay didn't answer to the end) again, further back
 *  each time, until it is past `floor` or nothing older comes. `floor` null: one ask. Rejects only when the first ask
 *  did. -> events; when it was cut before `floor`, `short: true` and `until`, where to read on from (null: the start) */
export async function readBack(filter, floor, ask, { pages = BACK_PAGES } = {}) {
  const first = await ask(filter) ?? [], out = [...first]
  const cut = until => Object.assign(out, { short: true, until })
  if (first.short) return cut(null)
  if (floor == null) return out
  const ids = new Set(out.map(e => e.id))
  const oldestOf = list => list.reduce((n, e) => Math.min(n, e.created_at), Infinity)
  let until = oldestOf(out)
  for (let n = 1, last = out; last.length >= MAYBE_CUT && until > floor; n++) {
    if (n >= pages) return cut(until)
    last = await Promise.resolve(ask({ ...filter, until })).catch(() => null) ?? { short: true }
    if (last.short) return cut(until)
    for (const e of last) if (!ids.has(e.id)) { ids.add(e.id); out.push(e) }
    // `until` takes in its own second: a full page of that second alone is stepped past.
    const oldest = oldestOf(last)
    if (last.length && oldest > until) return out // it doesn't go further back
    until = oldest < until ? oldest : until - 1
  }
  return out
}

// url -> per filter (dms.js dmFilters' order) { since, until } | undefined: what a cut read left out.
const gaps = new Map()
/** A read of `url` back to `since` was cut at `until` (null: at once). Two gaps become the one around both. */
export function noteGap(url, i, { since, until }) {
  const of = gaps.get(url) ?? [], old = of[i]
  of[i] = old ? { since: Math.min(old.since, since), until: old.until === null || until === null ? null : Math.max(old.until, until) } : { since, until }
  gaps.set(url, of)
}
const keepGaps = (url, of) => { if (of.some(Boolean)) gaps.set(url, of); else gaps.delete(url) }
/** `url` was read whole from now back to `floor`: a gap inside that is closed. */
export function closeGap(url, i, floor) {
  const of = gaps.get(url)
  if (of?.[i] && floor <= of[i].since) { of[i] = undefined; keepGaps(url, of) }
}
/** Hands the gaps of `urls` over to whoever reads them, and forgets those of any other relay. -> [{ url, i, since, until }] */
export function takeGaps(urls) {
  const out = urls.flatMap(url => (gaps.get(url) ?? []).flatMap((g, i) => (g ? [{ url, i, ...g }] : [])))
  gaps.clear()
  return out
}
/** How far back the next read of `url` must go to close its gap: a page that was reloaded no longer knows that itself. */
export const gapSince = (url, i) => gaps.get(url)?.[i]?.since ?? Infinity
export const gapsLeft = () => gaps.size
export const forgetGaps = () => gaps.clear()
