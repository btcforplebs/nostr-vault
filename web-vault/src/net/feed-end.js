// When a feed's Older has reached the end (iPhone and Mac: FeedPageEnd, #4273). One empty page used to end a feed for
// good, though a relay that is down, silent or answers "nothing" for a moment gives one too. An empty page is asked for
// again now, and it is the end after MAX_EMPTY_PAGES in a row. An Older page is asked relay by relay (relay-ask.js):
// pool.querySync can't tell "nothing older" from "no answer".
import { askRelay } from "./relay-ask.js"
import { oneAsk } from "./pool.js"

export const MAX_EMPTY_PAGES = 3
/** The wait before asking again after an empty page, longer each time. */
export const EMPTY_WAIT_MS = 2000

/** `query` for one Older page, in place of pool.querySync, and in `asked` and `failed` how many relays it asked for a
 *  page (a filter with `until`) and how many of them didn't answer. */
export function countedQuery(ask = askRelay) {
  const counted = { asked: 0, failed: 0 }, shared = oneAsk()
  counted.query = async (relays, filter, opts) => {
    const byId = new Map(), paging = filter.until !== undefined
    await Promise.all(relays.map(async url => {
      if (paging) counted.asked++
      const got = await ask(url, filter, { ...opts, ask: shared }).catch(e => { if (paging) counted.failed++; return e?.events ?? [] })
      for (const ev of got) if (!byId.has(ev.id)) byId.set(ev.id, ev)
    }))
    return [...byId.values()]
  }
  return counted
}

/** One feed's end. `page({ added, asked, failed })` after each Older page -> { state: "" | "end", wait: ms before the next
 *  one }; throws when no relay answered: that says nothing about the feed, so it is asked again on Try again. */
export function feedEnd() {
  let empty = 0
  return {
    page({ added, asked = 0, failed = 0 }) {
      if (added > 0) { empty = 0; return { state: "", wait: 0 } }
      if (!asked) return { state: "end", wait: 0 } // no relay left to ask
      if (failed >= asked) throw new Error("no relay answered")
      return ++empty >= MAX_EMPTY_PAGES ? { state: "end", wait: 0 } : { state: "", wait: empty * EMPTY_WAIT_MS }
    },
  }
}
