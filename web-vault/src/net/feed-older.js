// Following's Older from the network, with a scroll-back point per relay (Following missing-notes fix, shared plan item
// 2). Older used to go to the network only when the vault held fewer than half a page below the last note, and then
// asked every relay one `limit: 200` for 250 authors at once: a thin stretch was never filled, and a busy group's 200
// newest hid everyone else's (RESEARCH/NV_FOLLOWING_GAPS_WEB_2026_12_10.md cause 5). Now every Older asks the network,
// in groups of FEED_AUTHORS_PER_REQ, each relay from its own point: how far down that relay has been read for that
// group. A relay already read below the screen's last note is skipped; one that sent a short page has nothing older
// and isn't asked again; one that failed keeps its point and is asked again on the next Older.
// A full page that came out of newest-first order (relay.snort.social: feed-probe.js) isn't the newest notes below the
// point, so stepping past its oldest would skip the ones in between. That stretch is read again by time windows, each
// split in two while it comes back full, and the point moves only as far down as was read through (Tron, #3467).
import { FEED_AUTHORS_PER_REQ, FEED_KINDS } from "./sync.js"
import { planFor } from "./feed-outbox-plan.js"
import { askRelay } from "./relay-ask.js"
import { oneAsk } from "./pool.js"

/** Notes per relay per group on one Older. */
export const OLDER_PAGE = 100
/** How many times an out-of-order relay's stretch may be halved on one Older (at most 2^(n+1) - 1 more REQs). */
export const OLDER_WINDOW_DEPTH = 3
/** REQs in flight at once on one Older. */
const AT_ONCE = 6

/** The points for one Feed visit: `${url}|${first author}` -> unix seconds read down to (0: nothing older there). */
export const olderPoints = () => new Map()

/**
 * Asks the network for the follows' notes below `until`, stores the follows' feed kinds in `vault.feed`, and moves each
 * relay's point. `relays`: your read relays (asked about every follow); `plan`: the outbox plan (each extra relay about
 * its own follows). -> how many REQs failed (0 when all answered). `count`: its `asked` and `failed` are filled in with
 * how many REQs this Older had to send, and how many of those failed (feed-end.js).
 */
export async function fetchOlder({ vault, follows, relays, plan, until, points, count = {}, query = (r, f, o) => askRelay(r[0], f, o) }) {
  const jobs = []
  for (let i = 0; i < follows.length; i += FEED_AUTHORS_PER_REQ) {
    const part = follows.slice(i, i + FEED_AUTHORS_PER_REQ)
    for (const url of relays) jobs.push([url, part])
    for (const [url, authors] of planFor(plan, part)) jobs.push([url, authors])
  }
  const ask = oneAsk()
  let failed = 0
  count.asked = 0
  const run = async ([url, authors]) => {
    const key = `${url}|${authors[0]}`
    const point = points.get(key)
    if (point !== undefined && point <= until) return // read below the screen already, or nothing older there
    const from = point === undefined ? until : point
    count.asked++
    // Only the follows asked about and the feed's kinds: a follow's outbox can answer with anyone's (Tron, #2773).
    const want = new Set(authors)
    const get = async filter => {
      const page = await query([url], { kinds: FEED_KINDS, authors, ...filter, limit: OLDER_PAGE }, { maxWait: 8000, ask })
      for (const ev of page) if (want.has(ev?.pubkey) && FEED_KINDS.includes(ev.kind)) await vault.feed.event(ev).catch(() => {})
      return page
    }
    const oldestOf = (page, top) => page.reduce((m, e) => Math.min(m, e.created_at), top)
    // [lo, hi] by time, newest half first. -> the next `until` (everything above it was read), or lo - 1 when all was.
    const windows = async (lo, hi, depth) => {
      const page = await get({ since: lo, until: hi })
      if (page.length < OLDER_PAGE || hi - lo < 2) return lo - 1
      if (depth >= OLDER_WINDOW_DEPTH) return Math.max(lo, oldestOf(page, hi)) - 1 // still full this narrow: step as before
      const mid = Math.floor((lo + hi) / 2)
      const top = await windows(mid + 1, hi, depth + 1)
      return top > mid ? top : windows(lo, mid, depth + 1) // the newer half not read through: stop there
    }
    try {
      const page = await get({ until: from })
      if (page.length < OLDER_PAGE) { points.set(key, 0); return }
      const oldest = oldestOf(page, from)
      const unordered = page.some((e, i) => i > 0 && e.created_at > page[i - 1].created_at)
      points.set(key, Math.max(0, unordered && from - oldest >= 2 ? await windows(oldest, from, 0) : oldest - 1))
    } catch { failed++ } // a page failed: what was read is kept and the point stays, so the next Older asks again
  }
  const queue = jobs.values()
  await Promise.all(Array.from({ length: AT_ONCE }, async () => { for (const job of queue) await run(job) }))
  count.failed = failed
  return failed
}
