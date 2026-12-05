// Which relays to read a feed page from, and how far (LAUNCH-6a, bug+perf board 12-05). syncFeed asked every read
// relay for the same 500 notes and paged each one on its own, dropping copies only after they had downloaded: in the
// first signed-in minute that was 87% of the bytes, 2.5 MB for ~1,300 distinct notes from three relays
// (RESEARCH/NV_LAUNCH6_WEB_FIRST_MINUTE_2026_12_05.md). V-W1's shape for follower lists (#3056), for notes:
// - every relay is asked a small first page (FEED_PROBE) at once, so the first notes still come from the fastest;
// - the first relay that sends something asked for is the lead, and is paged to the end of the window;
// - then each other relay is judged on what it sent against everything in hand, and paged on only while a page
//   brings at least one note not in hand. A relay is dropped only on a FULL page with nothing new: a low count is
//   never enough (Tidy's condition), so a relay holding notes of its own spread through the window is read to the
//   end. A relay whose own notes all sit below a full page of copies is the one case this gives up; it is caught by
//   the next sync, which starts from the newest note held.

/** The first page each relay is asked for: small, since most of it is usually the same on every relay. */
export const FEED_PROBE = 100

/**
 * Pages `urls` with `ask(url, { until, limit })` -> { ids: the ids it sent that were asked for, n: notes on the page,
 * oldest: the page's oldest created_at } (never throws: a relay that fails answers { ids: [], n: 0 }). `since`: the
 * window's start; `pageSize`: every page after the first; `probe`: the first page (pageSize for one relay alone);
 * `maxPages` per relay, then `onCapped()`. -> once every relay is done
 */
export async function pageRelays(urls, ask, { pageSize, probe = FEED_PROBE, maxPages, since = 0, onCapped = () => {} }) {
  const have = new Set() // ids sent by a relay already read: the lead's, then each other's as it is read
  const follow = async (url, first, firstLimit, onlyNew) => {
    let r = first, limit = firstLimit, until
    for (let n = 1; ; n++) {
      const fresh = r.ids.filter(id => !have.has(id))
      for (const id of r.ids) have.add(id)
      // A short page: the relay has nothing older. A full page of nothing asked for: it answers with something else.
      if (r.n < limit || !r.ids.length) return
      if (onlyNew && !fresh.length) return // a full page, all of it in hand: what's left there is too
      if (n >= maxPages) { onCapped(); return }
      const next = fresh.length ? r.oldest : r.oldest - 1 // a page of nothing new is one second: step past it
      if (next < since || next === until) return
      until = next
      limit = pageSize
      r = await ask(url, { until, limit })
    }
  }
  const first = Math.min(probe, pageSize)
  const probes = urls.map(url => ask(url, { limit: first }).then(r => ({ url, r })))
  const lead = await firstWith(probes, p => p.r.ids.length > 0)
  if (lead) await follow(lead.url, lead.r, first, false)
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
