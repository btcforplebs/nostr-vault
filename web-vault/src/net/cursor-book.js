// One CursorBook (relay loading plan §1, lane W-L; the engine's E3 twin): a scroll-back point per (relay, filter chunk),
// so each relay is paged from its own oldest note and never from another relay's (the idea behind #3465/#3466/#3467,
// #3488/#3489/#3502, written once). Rules: docs/relay-loading/vectors.json "planner.cursor", README.md.
// - a page shorter than `limit`, or empty, means that key is done;
// - a full page (a cap hit) moves `until` to its own oldest created_at, inclusive (ids are deduped by the caller);
// - a full page all from one second steps to oldest - 1, or it would ask the same page forever.

/** The next point for one key after a page. `until`: the point it was asked at (null: from now). `page`: { count,
 *  oldest, all_same_second }. -> { done, until } */
export function advance(until, page, limit) {
  if (!page?.count || page.count < limit) return { done: true, until }
  return { done: false, until: page.all_same_second ? page.oldest - 1 : page.oldest }
}

/** A page's summary from its events, as `advance` takes it. */
export function pageOf(events) {
  const times = (events ?? []).map(e => e.created_at).filter(t => typeof t === "number")
  if (!times.length) return { count: 0, oldest: null, all_same_second: false }
  const oldest = Math.min(...times)
  return { count: times.length, oldest, all_same_second: times.every(t => t === oldest) }
}

export const cursorKey = (relay, chunk) => `${relay}|${chunk}`

export class CursorBook {
  #points = new Map() // key -> until (null: from now)
  #done = new Set()
  constructor(limit) { this.limit = limit }
  /** Where `key` is asked next: { until } (null: from now), or null once it is done. */
  next(key) { return this.#done.has(key) ? null : { until: this.#points.get(key) ?? null } }
  /** Move `key` on after `events` came back for it. -> { done, until } */
  apply(key, events) { return this.applyPage(key, pageOf(events)) }
  applyPage(key, page) {
    const r = advance(this.#points.get(key) ?? null, page, this.limit)
    if (r.done) this.#done.add(key)
    else this.#points.set(key, r.until)
    return r
  }
  /** Set a key's point (a restored book, or a test). */
  set(key, until) { this.#points.set(key, until); this.#done.delete(key) }
  /** The keys still with more to give. */
  live() { return [...this.#points.keys()].filter(k => !this.#done.has(k)) }
  /** Every point, as a plain object. */
  points() { return Object.fromEntries(this.#points) }
  clear() { this.#points.clear(); this.#done.clear() }
}
