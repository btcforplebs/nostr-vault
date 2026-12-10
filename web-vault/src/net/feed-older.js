// Following's Older from the network, with a scroll-back point per relay (Following missing-notes fix, shared plan item
// 2). Older used to go to the network only when the vault held fewer than half a page below the last note, and then
// asked every relay one `limit: 200` for 250 authors at once: a thin stretch was never filled, and a busy group's 200
// newest hid everyone else's (RESEARCH/NV_FOLLOWING_GAPS_WEB_2026_12_10.md cause 5). Now every Older asks the network,
// in groups of FEED_AUTHORS_PER_REQ, each relay from its own point: how far down that relay has been read for that
// group. A relay already read below the screen's last note is skipped; one that sent a short page has nothing older
// and isn't asked again; one that failed keeps its point and is asked again on the next Older.
import { FEED_AUTHORS_PER_REQ, FEED_KINDS } from "./sync.js"
import { planFor } from "./feed-outbox-plan.js"
import { askRelay } from "./relay-ask.js"
import { oneAsk } from "./pool.js"

/** Notes per relay per group on one Older. */
export const OLDER_PAGE = 100
/** REQs in flight at once on one Older. */
const AT_ONCE = 6

/** The points for one Feed visit: `${url}|${first author}` -> unix seconds read down to (0: nothing older there). */
export const olderPoints = () => new Map()

/**
 * Asks the network for the follows' notes below `until`, stores the follows' feed kinds in `vault.feed`, and moves each
 * relay's point. `relays`: your read relays (asked about every follow); `plan`: the outbox plan (each extra relay about
 * its own follows). -> how many REQs failed (0 when all answered)
 */
export async function fetchOlder({ vault, follows, relays, plan, until, points, query = (r, f, o) => askRelay(r[0], f, o) }) {
  const jobs = []
  for (let i = 0; i < follows.length; i += FEED_AUTHORS_PER_REQ) {
    const part = follows.slice(i, i + FEED_AUTHORS_PER_REQ)
    for (const url of relays) jobs.push([url, part])
    for (const [url, authors] of planFor(plan, part)) jobs.push([url, authors])
  }
  const ask = oneAsk()
  let failed = 0
  const run = async ([url, authors]) => {
    const key = `${url}|${authors[0]}`
    const point = points.get(key)
    if (point !== undefined && point <= until) return // read below the screen already, or nothing older there
    const from = point === undefined ? until : point
    let page
    try { page = await query([url], { kinds: FEED_KINDS, authors, until: from, limit: OLDER_PAGE }, { maxWait: 8000, ask }) } catch { failed++; return }
    // Only the follows asked about and the feed's kinds: a follow's outbox can answer with anyone's (Tron, #2773).
    const want = new Set(authors)
    for (const ev of page) if (want.has(ev?.pubkey) && FEED_KINDS.includes(ev.kind)) await vault.feed.event(ev).catch(() => {})
    points.set(key, page.length < OLDER_PAGE ? 0 : Math.max(0, page.reduce((m, e) => Math.min(m, e.created_at), from) - 1))
  }
  const queue = jobs.values()
  await Promise.all(Array.from({ length: AT_ONCE }, async () => { for (const job of queue) await run(job) }))
  return failed
}
