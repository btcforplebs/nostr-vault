// A profile's notes paged back per relay, not from the oldest note of the merged list. One sparse relay (50 notes back
// to October) next to a busy one (50 notes back to Dec 3) used to set the next page's `until` to October, so the busy
// relay was never asked for Nov 5 - Dec 3 and the profile skipped those days (Tom's jb55 check 2026-12-10). Here each
// relay keeps its own point (the oldest note it sent), a page asks each relay from its own point, and the list shows
// only down to the shallowest point of the relays that still have more: below it a relay may still hold notes the list
// hasn't heard of, so a gap would show. Notes kept from before (Haven /feed, the people store) below that line wait
// until the relays have paged down to them; on opening, `fillGap` pages down to the newest of them at once.
import { normalizeURL } from "nostr-tools/utils"

/** How many rounds the opening spends paging the relays down to the notes kept from before. */
export const GAP_ROUNDS = 3

const key = u => { try { return normalizeURL(u) } catch { return u } }

/** Per-relay points for one profile: url -> { until, done }. `until` is the oldest note the relay sent (asked again
 *  at or before it); `done` once a relay sent nothing older than its point. */
export const relayCursors = () => new Map()

/** Puts one relay's answer to an ask made at or before `until` (undefined: the newest page) and, for a gap fill, from
 *  `since` on, into its point. */
export function noteAnswer(cursors, relay, evs, { until, since } = {}) {
  const k = key(relay)
  const older = evs.filter(e => until == null || e.created_at < until)
  const prev = cursors.get(k)
  if (older.length) {
    const oldest = Math.min(...older.map(e => e.created_at))
    cursors.set(k, { until: prev?.until == null ? oldest : Math.min(prev.until, oldest), done: false })
  } else if (since != null && until != null) {
    // Nothing between `since` and its point: this relay has been read down to `since`.
    cursors.set(k, { until: Math.min(until, since), done: false })
  } else if (until != null || !prev) {
    cursors.set(k, { until: prev?.until ?? until, done: true })
  }
}

/** The relays still worth asking for older notes. */
export const liveRelays = cursors => [...cursors].filter(([, c]) => !c.done).map(([u]) => u)

/** The oldest time the list is complete down to: the shallowest point of the relays that still have more, or
 *  undefined when none has (nothing is held back then). */
export function frontier(cursors) {
  let f
  for (const c of cursors.values()) if (!c.done && c.until != null && (f == null || c.until > f)) f = c.until
  return f
}

/** `list` without the notes below the frontier (a gap may sit above them). */
export function clip(list, cursors) {
  const f = frontier(cursors)
  return f == null ? list : list.filter(e => e.created_at >= f)
}

/** One page from each of `relays`, each at or before its own point (`since`: no further back than that), the points
 *  moved on. `ask(relays, filter)` -> events. -> every event heard */
export async function pageRelays(cursors, relays, filter, ask, { since } = {}) {
  const pages = await Promise.all(relays.map(async r => {
    const c = cursors.get(key(r))
    if (c?.done) return []
    const until = c?.until
    if (since != null && until != null && until <= since) return []
    const evs = await ask([r], { ...filter, ...(until != null ? { until } : {}), ...(since != null ? { since } : {}) }).catch(() => [])
    noteAnswer(cursors, r, evs, { until, since })
    return evs
  }))
  return pages.flat()
}

/** On opening: while notes kept from before sit below the frontier (the list would hide them), page the live relays
 *  down to the newest of them, at most GAP_ROUNDS times. `held(until)` -> the newest kept note at or before `until`;
 *  `page(relays, since)` asks one round. */
export async function fillGap(cursors, held, page, { rounds = GAP_ROUNDS } = {}) {
  for (let i = 0; i < rounds; i++) {
    const f = frontier(cursors)
    if (f == null) return
    const below = await held(f - 1)
    if (!below) return
    await page(liveRelays(cursors), below.created_at)
    if (frontier(cursors) === f) return
  }
}
