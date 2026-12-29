// Where the next page of older messages starts. A relay sends a page newest first, but one that arrives live meanwhile
// (before EOSE) comes in between, and a private message is dated up to two days back (NIP-59): taking the oldest date
// of the page as its end skipped everything between that one and the page's real end, up to 1,800 of 2,000 messages.
// Group chats read their older pages with it too (group-older.js): anyone can send a group message with an old date.

/** This part of a full page is asked for twice: a live one right before EOSE looks like the page's last. */
export const OVERLAP = 0.1
/** A page shorter than this holds all the relay had, so nothing is behind it to skip. */
export const MAYBE_CUT = 50

/** The dates of `evs` that are in the page's order: the longest run, in the order they came, that never gets newer. */
function inOrder(evs) {
  const ends = [], before = [] // ends[k]: the event ending the best run of k + 1; before[i]: the one ahead of i in its run
  evs.forEach((e, i) => {
    let lo = 0, hi = ends.length
    while (lo < hi) { const mid = (lo + hi) >> 1; if (evs[ends[mid]].created_at >= e.created_at) lo = mid + 1; else hi = mid }
    before[i] = lo ? ends[lo - 1] : -1
    ends[lo] = i
  })
  const run = []
  for (let i = ends.at(-1) ?? -1; i >= 0; i = before[i]) run.push(evs[i].created_at)
  return run // oldest first
}

/** The `until` for the page after `evs`, as they came; `until` was this page's (null: the newest). It takes in its own
 *  second, and always moves back: a page mostly of that second is stepped past. */
export function nextUntil(evs, until = null) {
  if (!evs.length) return until
  const run = inOrder(evs)
  // A relay that sends a page in no order at all: its own dates, then.
  const dates = run.length * 2 >= evs.length ? run : evs.map(e => e.created_at).sort((a, b) => a - b)
  const end = dates[evs.length >= MAYBE_CUT ? Math.floor(dates.length * OVERLAP) : 0]
  return until === null ? end : Math.min(end, until - 1)
}
