// Which relays to read a feed page from, and how far (LAUNCH-6a, bug+perf board 12-05). syncFeed asked every read
// relay for the same 500 notes and paged each one on its own, dropping copies only after they had downloaded: in the
// first signed-in minute that was 87% of the bytes, 2.5 MB for ~1,300 distinct notes from three relays
// (RESEARCH/NV_LAUNCH6_WEB_FIRST_MINUTE_2026_12_05.md). V-W1's shape for follower lists (#3056), for notes:
// - every relay is asked a small first page (FEED_PROBE) at once, so the first notes still come from the fastest;
// - the first relay that sends something asked for is the lead, and is paged to the end of the window;
// - then each other relay is judged on what it sent against everything in hand, and paged on only while a page
//   brings at least one note not in hand. A relay is dropped only on a FULL page with nothing new: a low count is
//   never enough (Tidy's condition), so a relay holding notes of its own spread through the window is read to the
//   end. A relay whose own notes all sit below a full page of copies is the one case this gives up.
// A page that failed (the relay closed the REQ, said "slow down", or sent no EOSE: relay-ask.js) ends that relay and
// is reported with onFailed(url), so the sync doesn't move that relay's scroll-back point (feed-marks.js) and the next
// sync asks it for the stretch again. Each relay may start at its own `since` (its scroll-back point).
// Paging by `until` trusts a full page to be the relay's newest notes. Some relays send some other 100 out of order
// (relay.snort.social, 2026-12-10: a full page spanning 36 h, missing a follow's 35 notes from 14 h ago), and stepping
// `until` past that page lost the rest for good. A full page that came out of order is read again by time windows
// instead, each split in two while it comes back full (WINDOW_DEPTH deep at most).

/** The first page each relay is asked for: small, since most of it is usually the same on every relay. */
export const FEED_PROBE = 100
/** How many times a window of an out-of-order relay may be halved. */
export const WINDOW_DEPTH = 5

/**
 * Pages `urls` with `ask(url, { until, limit, since })` -> { ids: the ids it sent that were asked for, n: notes on the
 * page, oldest: the page's oldest created_at, failed: true when the relay didn't answer, unordered: true when it sent
 * them out of newest-first order } (never throws; `since` is given only for a window, else the relay's own start). `since`: the
 * window's start, or a function url -> that relay's start; `pageSize`: every page after the first; `probe`: the first
 * page (pageSize for one relay alone); `maxPages` per relay, then `onCapped(url)`; `onFailed(url)` for a failed page.
 * `onLead()` once the lead's first page is in, `onRead()` once the lead is paged to its end (neither runs without one).
 * -> once every relay is done
 */
export async function pageRelays(urls, ask, { pageSize, probe = FEED_PROBE, maxPages, since = 0, onCapped = () => {}, onFailed = () => {}, onLead = () => {}, onRead = () => {} }) {
  const sinceOf = typeof since === "function" ? since : () => since
  const have = new Set() // ids sent by a relay already read: the lead's, then each other's as it is read
  const follow = async (url, first, firstLimit, onlyNew, failedToo = () => {}) => {
    let r = first, limit = firstLimit, until
    const pages = { n: 1 }
    for (; ; pages.n++) {
      const fresh = r.ids.filter(id => !have.has(id))
      for (const id of r.ids) have.add(id)
      if (r.failed) { onFailed(url); failedToo(); return }
      // A short page: the relay has nothing older. A full page of nothing asked for: it answers with something else.
      if (r.n < limit || !r.ids.length) return
      // A full page out of order isn't its newest: read what is left of the window by time instead.
      if (r.unordered) return windows(url, sinceOf(url), until ?? Math.floor(Date.now() / 1000) + 600, 0, pages)
      if (onlyNew && !fresh.length) return // a full page, all of it in hand: what's left there is too
      if (pages.n >= maxPages) { onCapped(url); return }
      const next = fresh.length ? r.oldest : r.oldest - 1 // a page of nothing new is one second: step past it
      if (next < sinceOf(url) || next === until) return
      until = next
      limit = pageSize
      r = await ask(url, { until, limit })
    }
  }
  // [lo, hi] from one relay, halved while it comes back full. Newest half first, so the feed fills from the top.
  const windows = async (url, lo, hi, depth, pages) => {
    if (pages.n >= maxPages) { onCapped(url); return }
    pages.n++
    const r = await ask(url, { since: lo, until: hi, limit: pageSize })
    for (const id of r.ids) have.add(id)
    if (r.failed) { onFailed(url); return }
    if (r.n < pageSize || hi - lo < 2 || depth >= WINDOW_DEPTH) { if (r.n >= pageSize && depth >= WINDOW_DEPTH) onCapped(url); return }
    const mid = Math.floor((lo + hi) / 2)
    await windows(url, mid + 1, hi, depth + 1, pages)
    await windows(url, lo, mid, depth + 1, pages)
  }
  const first = Math.min(probe, pageSize)
  const probes = urls.map(url => ask(url, { limit: first }).then(r => ({ url, r })))
  const lead = await firstWith(probes, p => p.r.ids.length > 0 && !p.r.failed)
  if (lead) {
    let bad = false
    onLead()
    await follow(lead.url, lead.r, first, false, () => { bad = true })
    if (!bad) onRead()
  }
  await Promise.all(probes.map(async p => { const q = await p; if (q !== lead) await follow(q.url, q.r, first, true) }))
}

/** The first of `promises` to settle with a value `ok` accepts, or null once all have settled without one. */
function firstWith(promises, ok) {
  return new Promise(resolve => {
    let left = promises.length
    if (!left) return resolve(null)
    for (const p of promises) p.then(v => { if (ok(v)) resolve(v) }, () => {}).finally(() => { if (--left === 0) resolve(null) })
  })
}
