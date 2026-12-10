// A scroll-back point per relay for the Following sync (Following missing-notes fix, shared plan items 2 and 4). The
// sync used to start every relay at "the newest note held from anyone, less 10 minutes": a note a relay didn't send
// once (it timed out, said "slow down", or the note arrived late with an older time) was before that line on every
// later sync, so it was never asked for again (RESEARCH/NV_FOLLOWING_GAPS_WEB_2026_12_10.md cause 3). Now each relay
// keeps the time its last sync that fully answered began, and the next sync asks it from there less FEED_OVERLAP_S. A
// relay that failed keeps its old point, so the next sync asks it for the whole stretch again.
// Kept per account in this browser (localStorage): { url: unix seconds }.

/** How far back past a relay's point each sync asks it again, for notes that arrive late or with a clock behind. An hour
 *  cost ~640 notes on every two-minute background sync for 1,066 follows (harness 2026-12-10); a relay that failed
 *  keeps its own older point, so the overlap only has to cover late arrivals. */
export const FEED_OVERLAP_S = 900
/** A relay with no point yet (new to this browser, or an outbox relay picked for the first time) is asked this far
 *  back. Points are per relay, not per follow: a new follow placed on a relay that already has a point is read from
 *  that point less the overlap, as master read it from the newest note held (Tron, #3467 low). */
export const FEED_FIRST_WINDOW_S = 2 * 86400
/** Points older than this are dropped: a relay not read for a month starts again like a new one. */
const KEEP_S = 30 * 86400

const keyOf = me => `nv-feed-marks:${me}`

/** This account's points, or an empty store for no account (tests, a guest): it reads nothing and keeps nothing. */
export function relayMarks(me, { storage = globalThis.localStorage } = {}) {
  let marks = {}
  if (me) try { marks = JSON.parse(storage?.getItem(keyOf(me)) ?? "{}") ?? {} } catch {}
  return {
    get: url => (typeof marks[url] === "number" ? marks[url] : null),
    /** Move these relays' points to `at` (unix seconds) and save. */
    set(urls, at) {
      if (!me || !urls.length) return
      for (const url of urls) marks[url] = Math.max(marks[url] ?? 0, at)
      for (const [url, t] of Object.entries(marks)) if (at - t > KEEP_S) delete marks[url]
      try { storage?.setItem(keyOf(me), JSON.stringify(marks)) } catch {}
    },
  }
}

/**
 * Where a relay's sync starts. `mark`: its point (or null); `top`: the newest note held from any follow (or null);
 * `now`: unix seconds. With a point (not later than `now`): the point less the overlap. Without: the last FEED_FIRST_WINDOW_S, or from `top`
 * when that is further back (a vault last synced a week ago reads the whole week, as before). With nothing held at all
 * the points are ignored: a vault that was emptied (or a new one beside old points) fills its whole first window.
 */
export function relaySince(mark, { top = null, now }) {
  const held = top !== null && top !== undefined
  // A point later than now came from a clock that ran fast: it counts as no point, or every sync would ask after it
  // and get nothing until real time caught up (Tron, #3467).
  if (held && mark !== null && mark !== undefined && mark <= now) return mark - FEED_OVERLAP_S
  const first = now - FEED_FIRST_WINDOW_S
  return (held ? Math.min(top, first) : first) - FEED_OVERLAP_S
}
