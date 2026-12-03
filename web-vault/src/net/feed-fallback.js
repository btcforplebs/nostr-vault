// A first feed that can't sync tries again by itself and falls back to the default relays
// (RESEARCH/NV_FIRST_RUN_WEB_2026_12_03.md Break B, Logen go ee12548d). A new account reads only its own two relays;
// when neither opened, "Sync failed (no relay reachable)" stayed on an empty feed for good, while the default relays
// were up the whole time.
import { DEFAULT_RELAYS, uniq } from "./pool.js"

/** The relays a sync reads: `relays` when one of them opens, else those plus the defaults once one of the defaults
 *  opens (your own still join if they come up). Throws "no relay reachable" when none of either opens. */
export async function reachableRead(relays, reach, fallback = DEFAULT_RELAYS) {
  try { await reach(relays); return relays } catch {}
  const extra = fallback.filter(u => !relays.includes(u))
  if (extra.length) {
    try { await reach(extra); return uniq([...relays, ...extra]) } catch {}
  }
  throw new Error("no relay reachable")
}

/** Waits between an empty Following feed's tries after a failed sync (ms); the last one repeats. */
export const FEED_RETRY_MS = [3000, 6000, 12000, 20000, 30000]
export const feedRetryWait = n => FEED_RETRY_MS[Math.min(n, FEED_RETRY_MS.length - 1)]

/** The line an empty feed shows after a failed sync, in plain words (with notes on screen the old line stays). */
export const FEED_FAILED_EMPTY = "Couldn't reach the network yet. Trying again…"
export const feedFailedLine = (err, have) => have ? `Sync failed (${err}): showing your saved feed` : FEED_FAILED_EMPTY

/** Should an empty Following feed try again on its own? After a failed sync, with follows, nothing shown. */
export const shouldRetryFeed = ({ failed, have, follows }) => !!failed && !have && follows > 0
