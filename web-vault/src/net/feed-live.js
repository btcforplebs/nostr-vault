// New posts from live subscriptions, as on the iPhone (FeedService+FeedSubscription.swift keeps the feed REQ open after
// EOSE), not a poll. Following: one REQ per 100 follows on the read relays, from now on; each note that arrives is a
// follow's feed kind, is saved to Haven /feed as a sync would save it, and is handed on in batches, so a burst draws
// once. Global, Hashtag and Discover (FeedScreen) keep their own filters open the same way and save nothing. When every
// relay has closed the subscription (asleep, offline), it opens again after RETRY_MS and the caller fetches what was
// missed.
import { pool } from "./pool.js"
import { FEED_KINDS, FEED_AUTHORS_PER_REQ, storeAll } from "./sync.js"

export const LIVE_BATCH_MS = 1500
export const LIVE_RETRY_MS = 30_000
const AUTHORS_PER_REQ = FEED_AUTHORS_PER_REQ // 100: big REQs are the ones relays cut or refuse

/**
 * Keeps `filters` open on `relays` (one REQ each), each from `since`. Each event `keep` accepts, once, joins a batch;
 * `save(evs)` (optional) stores a batch and says how many were new; `onNotes(evs)` gets each batch with something new;
 * a batch `save` threw on comes as `onNotes(evs, { unsaved: true })`.
 * `onReopen()`: every REQ dropped and has been opened again from about now, so whatever came in between needs fetching.
 * -> close()
 */
export function watchLive({ filters, relays, keep = () => true, save = null, onNotes, onReopen = () => {}, since = Math.floor(Date.now() / 1000),
  subscribe = (urls, filter, params) => pool.subscribeMany(urls, filter, params), batchMs = LIVE_BATCH_MS, retryMs = LIVE_RETRY_MS,
  setTimer = setTimeout, clearTimer = clearTimeout }) {
  const seen = new Set()
  let batch = [], flushAt = null, retry = null, subs = [], stopped = false
  const flush = async () => {
    flushAt = null
    const evs = batch
    batch = []
    if (stopped || !evs.length) return
    let n
    try { n = save ? await save(evs) : evs.length } catch {
      // The save failed (Haven runs on the page's thread and can stall: "no answer to EVENT in 15000 ms", Logen
      // 2026-11-03). The batch is still handed on, marked unsaved so the caller shows it from memory, and its ids
      // leave `seen`, so a later copy (another relay, the reopen) is taken and saved.
      for (const ev of evs) seen.delete(ev.id)
      n = 0
      if (!stopped) try { onNotes(evs, { unsaved: true }) } catch {}
    }
    if (n && !stopped) try { onNotes(evs) } catch {}
  }
  const take = ev => {
    if (stopped || !ev?.id || seen.has(ev.id) || !keep(ev)) return
    seen.add(ev.id)
    batch.push(ev)
    if (!flushAt) { flushAt = setTimer(flush, batchMs); flushAt?.unref?.() }
  }
  const open = from => {
    let closed = 0
    subs = filters.map(f => subscribe(relays, { ...f, since: from }, {
      onevent: take,
      // Every relay closed this one. Once all have closed, open again later and let the caller catch up.
      onclose: () => {
        if (stopped || ++closed < filters.length || retry) return
        retry = setTimer(() => { retry = null; if (stopped) return; open(Math.floor(Date.now() / 1000) - 60); onReopen() }, retryMs)
        retry?.unref?.()
      },
    }))
  }
  if (filters.length) open(since)
  return () => {
    stopped = true
    if (flushAt) clearTimer(flushAt)
    if (retry) clearTimer(retry)
    for (const s of subs) s.close()
  }
}

/** Following: one REQ per 100 follows, for the feed's kinds; each follow's note is saved to Haven /feed as a sync
 *  would save it, and `onNotes` gets the batches that saved something. `outboxes` (a Map url -> [pubkey], or a
 *  Promise of one) adds each extra relay for its follows. */
export function watchFollowing({ vault, follows, outboxes = null, ...rest }) {
  const authors = new Set(follows), list = [...authors]
  const filters = []
  for (let i = 0; i < list.length; i += AUTHORS_PER_REQ) filters.push({ kinds: FEED_KINDS, authors: list.slice(i, i + AUTHORS_PER_REQ) })
  const keep = ev => authors.has(ev.pubkey) && FEED_KINDS.includes(ev.kind), save = evs => storeAll(vault.feed, evs)
  const closes = [watchLive({ ...rest, filters, keep, save })]
  // The follows' own outboxes (feed-outbox-plan.js, W-O1): each extra relay kept open for the follows it was picked
  // for. Their reopen isn't the caller's catch-up signal: your relays' is, and that sync reads the outboxes too.
  let stopped = false
  Promise.resolve(outboxes).then(plan => {
    if (stopped || !plan) return
    for (const [url, picked] of plan) {
      const fs = []
      for (let i = 0; i < picked.length; i += AUTHORS_PER_REQ) fs.push({ kinds: FEED_KINDS, authors: picked.slice(i, i + AUTHORS_PER_REQ) })
      closes.push(watchLive({ ...rest, relays: [url], filters: fs, keep, save, onReopen: () => {} }))
    }
  }).catch(() => {})
  return () => { stopped = true; closes.forEach(c => c()) }
}
