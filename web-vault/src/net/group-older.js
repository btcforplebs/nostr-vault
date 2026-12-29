// A group chat's messages older than the 200 its open chat reads first (group-sync.js historyFilters), a page at a time
// as you scroll up (components/chat-pages.js), until the group's relay has nothing older. A page's reactions and deletes
// come with it: the open chat's own REQ covers only the newest ones. A relay that doesn't answer, or refuses, hasn't
// said there is nothing older: it can be asked again.
import { nextUntil } from "./dm-page-end.js"
import { ADMIN_KINDS } from "./group-admin.js"
import { GROUP_KINDS, contentFilter, groupHost } from "./group-ref.js"
import { groupReadKit as kit } from "./groups.js"

export const OLDER_PAGE = 100
const FIRST = 200 // contentFilter's own limit (group-ref.js)
export const olderTimings = { wait: 8000, extras: 3000 }
/** Pages that brought nothing new (read before, or deleted) before it waits for the next scroll. */
const EMPTY_PAGES = 20

const START = { until: null, busy: false, failed: "", done: false }
/** { busy, failed, done } for `ref`'s chat. */
export const groupOlder = ref => kit.group(ref).older ?? START

/** One REQ's answer -> { evs, ok }: `ok` false when the relay closed it or didn't answer in time. */
function ask(relay, filters, wait) {
  return new Promise(resolve => {
    const evs = []
    let sub = null, over = false
    const end = ok => { if (over) return; over = true; clearTimeout(timer); try { sub?.close() } catch {} resolve({ evs, ok }) }
    const timer = setTimeout(() => end(false), wait)
    // nostr-tools calls oneose itself after eoseTimeout: past our own wait, so an EOSE here is the relay's.
    try { sub = relay.subscribe(filters, { eoseTimeout: wait * 4, onevent: ev => evs.push(ev), oneose: () => end(true), onclose: () => end(false) }) } catch { end(false) }
    if (over) try { sub?.close() } catch {}
  })
}

/** The next page of `ref`'s open chat. Does nothing while one is on its way, once all is here, or (without `retry`)
 *  after a failure. */
export async function loadOlderInGroup(ref, { retry = false } = {}) {
  const g = kit.group(ref), h = kit.history(ref), relay = kit.relay(ref), gen = kit.gen()
  // The first 200 come first: they say where the older ones start.
  if (g.older?.busy || g.older?.done || (g.older?.failed && !retry) || (!h?.eosed && !retry)) return
  const o = g.older = { ...START, until: g.older?.until ?? firstEnd(g, h), busy: true }
  const same = () => gen === kit.gen() && g.older === o
  kit.emit()
  const s = { role: "history", ref, eosed: false, oldest: 0 }
  const failed = () => { if (same()) o.failed = groupHost(ref) }
  try {
    if (!relay?.connected) return failed()
    for (let n = 0; n < EMPTY_PAGES && same(); n++) {
      const { evs, ok } = await ask(relay, [contentFilter(ref, { limit: OLDER_PAGE, ...(o.until == null ? {} : { until: o.until }) })], olderTimings.wait)
      if (!same()) return
      if (evs.length) {
        const ids = evs.map(e => e.id)
        const extras = await ask(relay, [
          { kinds: [GROUP_KINDS.reaction], "#h": [ref.id], "#e": ids, limit: 500 }, { kinds: [ADMIN_KINDS.deleteEvent], "#h": [ref.id], "#e": ids, limit: 100 },
        ], olderTimings.extras)
        if (!same()) return
        const had = new Set(g.messages.map(m => m.id))
        for (const ev of [...evs, ...extras.evs]) kit.receive(ev, s)
        if (ok) advance(o, evs)
        if (!ok) return failed()
        if (g.messages.some(m => !had.has(m.id))) return
      } else if (!ok) return failed()
      else o.done = true
      if (o.done) return
    }
  } finally { if (same()) { o.busy = false; kit.emit() } }
}

/** Where the first 200 end. The oldest date they brought can be a live one's, sent with an old date (before their EOSE
 *  or after), so it's never taken as older than the newest messages here say (dm-page-end.js). */
function firstEnd(g, h) {
  if (!Number.isFinite(h?.oldest)) return null
  const newest = g.messages.slice(-FIRST).reverse().map(m => ({ created_at: m.at }))
  return newest.length ? Math.max(h.oldest, nextUntil(newest)) : h.oldest
}

/** A page moves `until` on (dm-page-end.js): nothing older came, in a page that isn't full, is the end. */
function advance(o, evs) {
  if (evs.length < OLDER_PAGE && !evs.some(e => o.until == null || e.created_at < o.until)) o.done = true
  else o.until = nextUntil(evs, o.until)
}
