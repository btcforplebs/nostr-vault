// One REQ to one relay that says whether the relay answered (Following missing-notes fix, shared plan item 4). The
// pool's querySync answers with what came in however the REQ ended: a relay that closed it ("rate-limited: slow down",
// "auth-required", "blocked"), one that wouldn't connect, and one that never sent EOSE (nostr-tools' eoseTimeout fires
// the same oneose as a real EOSE) all looked like "no notes", and the sync moved on past notes it never got
// (RESEARCH/NV_FOLLOWING_GAPS_WEB_2026_12_10.md cause 6). Here only a real EOSE is an answer; the rest reject.
import { pool as livePool } from "./pool.js"

const EOSE = "closed automatically on eose"

/**
 * The events `url` holds for `filter`. Resolves on EOSE. Rejects with an Error carrying `relay`, `reason` and
 * `events` (what came before the failure, still good to keep) when the relay closes the REQ, can't be reached or
 * refused by the pool, or sends no EOSE within `maxWait`. `ask`: pool.js oneAsk, shared over one sync. `quickConnect`:
 * false waits for the relay's whole connect rather than skipping it once another relay of `ask` is open (a retry).
 */
export function askRelay(url, filter, { maxWait = 8000, ask, quickConnect = true, pool = livePool } = {}) {
  return new Promise((resolve, reject) => {
    const events = []
    let done = false, sub = null
    const fail = reason => Object.assign(new Error(`${url}: ${reason}`), { relay: url, reason, events })
    const end = (err, closeSub) => {
      if (done) return
      done = true
      clearTimeout(timer)
      if (closeSub) try { sub?.close("timed out") } catch {}
      if (err) reject(err); else resolve(events)
    }
    // Ours, before nostr-tools' own: theirs (eoseTimeout = maxWait) would call it an EOSE.
    const timer = setTimeout(() => end(fail("no EOSE in time"), true), maxWait)
    timer?.unref?.() // Node (tests, the harness): a wait alone doesn't keep the process up
    try {
      sub = pool.subscribeEose([url], filter, {
        ask,
        quickConnect,
        maxWait: maxWait + 5000,
        onevent: ev => { if (!done) events.push(ev) },
        onclose: reasons => {
          const reason = (Array.isArray(reasons) ? reasons[0]?.reason : reasons) ?? "closed"
          end(reason === EOSE ? null : fail(String(reason)))
        },
      })
    } catch (e) { end(fail(String(e?.message ?? e))) }
  })
}
