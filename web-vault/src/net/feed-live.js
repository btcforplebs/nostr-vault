// New posts from live subscriptions, as on the iPhone (FeedService+FeedSubscription.swift keeps the feed REQ open after
// EOSE), not a poll. Following: one REQ per 100 follows on the read relays, from now on; each note that arrives is a
// follow's feed kind, is saved to Haven /feed as a sync would save it, and is handed on in batches, so a burst draws
// once. Global, Hashtag and Discover (FeedScreen) keep their own filters open the same way and save nothing. When every
// relay has closed the subscription (asleep, offline), it opens again after RETRY_MS and the caller fetches what was
// missed.
import { pool } from "./pool.js"
import { FEED_KINDS, FEED_AUTHORS_PER_REQ, storeAll } from "./sync.js"
import { paced } from "./low-data.js"

export const LIVE_BATCH_MS = 1500
/** In Low data new notes are handed on every 10 s instead (fewer redraws and image loads). */
export const LIVE_BATCH_LOW_MS = 10_000
export const LIVE_RETRY_MS = 30_000
/** Filters carried by one REQ (runtime weight round 3: Following held one REQ per 100 follows on every relay, 12 of the
 *  68 REQs open at the end of a 10-minute visit; 10 filters is 1,000 follows, well under relays' filter caps). */
export const LIVE_FILTERS_PER_REQ = 10
// A close that is the connection going (or us), not the relay refusing what was asked.
const GONE = /relay connection|connection (failed|closed|timed out|skipped)|relay skipped|slow to connect|websocket|closed by (caller|us)|closed automatically|timed? ?out|abort|^$/i
const refused = reasons => (Array.isArray(reasons) ? reasons : [reasons]).some(r => !GONE.test(String(r?.reason ?? r ?? "")))
const AUTHORS_PER_REQ = FEED_AUTHORS_PER_REQ // 100: big REQs are the ones relays cut or refuse

/**
 * Keeps `filters` open on `relays`, each from `since`: one REQ per relay for up to LIVE_FILTERS_PER_REQ of them (a relay
 * that refuses one with several filters gets one REQ per filter from then on). Each event `keep` accepts, once, joins a batch;
 * `save(evs)` (optional) stores a batch and says how many were new; `onNotes(evs)` gets each batch with something new;
 * a batch `save` threw on comes as `onNotes(evs, { unsaved: true })`.
 * `onReopen()`: every REQ dropped and has been opened again from about now, so whatever came in between needs fetching.
 * -> close()
 */
export function watchLive({ filters, relays, keep = () => true, save = null, onNotes, onReopen = () => {}, since = Math.floor(Date.now() / 1000),
  subscribe = null, subscribeAll = null, batchMs = paced(LIVE_BATCH_MS, LIVE_BATCH_LOW_MS), retryMs = LIVE_RETRY_MS,
  setTimer = setTimeout, clearTimer = clearTimeout }) {
  // `subscribe(urls, filter, params)`: one filter per REQ; `subscribeAll(urls, filters, params)`: several in one REQ per
  // relay. A caller (a test) that passes only `subscribe` gets one REQ per filter, as before.
  const one = subscribe ?? ((urls, filter, params) => pool.subscribeMany(urls, filter, params))
  const many = subscribeAll ?? (subscribe ? null : (urls, fs, params) => pool.subscribeMap(urls.flatMap(url => fs.map(filter => ({ url, filter }))), params))
  let split = !many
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
    const reqs = []
    for (let i = 0; i < filters.length; i += split ? 1 : LIVE_FILTERS_PER_REQ) reqs.push(filters.slice(i, i + (split ? 1 : LIVE_FILTERS_PER_REQ)).map(f => ({ ...f, since: from })))
    subs = reqs.map(fs => (fs.length === 1 ? one(relays, fs[0], params(fs)) : many(relays, fs, params(fs))))
    function params(fs) { return {
      onevent: take,
      // Every relay closed this one. Once all have closed, open again later and let the caller catch up.
      onclose: reasons => {
        if (fs.length > 1 && refused(reasons)) split = true
        if (stopped || ++closed < reqs.length || retry) return
        retry = setTimer(() => { retry = null; if (stopped) return; open(Math.floor(Date.now() / 1000) - 60); onReopen() }, retryMs)
        retry?.unref?.()
      },
    } }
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
