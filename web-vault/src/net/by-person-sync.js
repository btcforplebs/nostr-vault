// Keeps Haven /feed fresh for the By person feed (net/by-person.js) with the Following feed's own read: its sync
// (net/sync.js syncFeed over followingRelays + the follows' outboxes), only when none ran in the last FRESH_MS
// (feed-synced.js, the mark the Following feed sets and reads), and joining a first sign-in's fill rather than
// starting another. No relay of its own and no extra fetch: it is the same sync Following would run.
import { syncFeed } from "./sync.js"
import { markSynced, syncedRecently } from "./feed-synced.js"
import { backgroundFill } from "./vault-ready.js"
import { followingRelays, sharedFollowingPlan } from "./feed-outbox-plan.js"

let running = null // one at a time across both layouts

/** -> true when a sync ran (so the list should be read again), false when none was needed or it failed. */
export async function freshenFeed({ vault, me, account }, { recently = syncedRecently, sync = syncFeed, fill = backgroundFill, online = () => globalThis.navigator?.onLine !== false } = {}) {
  const follows = account?.follows ?? []
  if (!follows.length || recently(me, follows) || !online()) return false
  if (running) return running
  running = (async () => {
    try {
      const filling = fill()
      if (filling) await filling.join(() => {})
      else { const relays = followingRelays(account); await sync(vault, follows, relays, { outboxes: () => sharedFollowingPlan({ me, vault, follows, relays }), me }) }
      markSynced(me, follows)
      return true
    } catch { return false } finally { running = null }
  })()
  return running
}
