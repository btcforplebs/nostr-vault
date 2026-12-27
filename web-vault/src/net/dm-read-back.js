// One relay's messages back to a date, a page at a time. A relay answers with at most `limit` events, or its own lower
// cap, newest first: someone away for longer than that got the newest ones, and the ones between those and what they
// already had were never asked for.

/** An answer this long may have been cut by the relay's own cap. */
export const MAYBE_CUT = 50
/** At most this many pages in one look (10,000 messages at 500). */
export const BACK_PAGES = 20

/** Asks `ask(filter)` (-> events) again, further back each time, until it is past `floor` or nothing new comes.
 *  `floor` null: one ask. Rejects only when the first ask did; a later one that fails keeps what came. -> events */
export async function readBack(filter, floor, ask, { pages = BACK_PAGES } = {}) {
  const evs = await ask(filter), out = [...(evs ?? [])]
  if (floor == null) return out
  const ids = new Set(out.map(e => e.id))
  const oldestOf = list => list.reduce((n, e) => Math.min(n, e.created_at), Infinity)
  let until = oldestOf(out)
  for (let n = 1, last = out; n < pages && last.length >= MAYBE_CUT && until > floor; n++) {
    let page
    try { page = await ask({ ...filter, until }) } catch { break }
    last = page ?? []
    const fresh = last.filter(e => !ids.has(e.id))
    if (!fresh.length) break
    for (const e of fresh) { ids.add(e.id); out.push(e) }
    until = Math.min(until, oldestOf(fresh))
  }
  return out
}
