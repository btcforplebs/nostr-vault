// The live chat's subscription, which a hidden page lets go of (perf review 2026-12-02 #5: the chat's REQ stayed
// open in a hidden tab, and every message re-checked every signature to redraw a chat nobody could see). Hidden, the
// subscription closes at once; shown again, it opens from a little before it closed, so nothing said meanwhile is
// missed, and what was already seen is skipped.
import { chatFilter } from "./live.js"

/** Clock slack, in seconds, when asking again for what was said while the page was hidden. */
export const REJOIN_SLACK_S = 60

/**
 * The stream's chat: what relays have (`pool.querySync`), then what is said live (`pool.subscribeMany`), each new
 * event once into `evs` (Map id → event), `changed()` after each batch. `onFail()` when the first ask fails.
 * -> close(). `doc` and `now` (seconds) are for tests.
 */
export function openChatFeed({ pool, relays, stream, evs, changed, onFail, doc = globalThis.document, now = () => Math.floor(Date.now() / 1000) }) {
  let live = true, sub = null, started = false, closedAt = 0
  const add = ev => (evs.has(ev.id) ? false : (evs.set(ev.id, ev), true))
  const open = since => { sub = pool.subscribeMany(relays, chatFilter(stream, since), { onevent: ev => { if (add(ev)) changed() } }) }
  const hidden = () => doc?.visibilityState === "hidden"
  const visibility = () => {
    if (!live || !started) return
    if (hidden()) { if (sub) { sub.close(); sub = null; closedAt = now() } }
    else if (!sub) open(closedAt ? closedAt - REJOIN_SLACK_S : now())
  }
  pool.querySync(relays, chatFilter(stream), { maxWait: 8000 }).then(list => {
    if (!live) return
    for (const ev of list) add(ev)
    changed()
    started = true
    if (hidden()) closedAt = now()
    else open(now())
  }).catch(() => { if (live) onFail?.() })
  doc?.addEventListener?.("visibilitychange", visibility)
  return () => { live = false; sub?.close(); sub = null; doc?.removeEventListener?.("visibilitychange", visibility) }
}
