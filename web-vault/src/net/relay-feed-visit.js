// "Open" on a relay's special feed: the Relays feed on that one address. That feed reads the relays you picked, and a
// post from it goes only to those, so the pick itself changes and yours is kept here to go back to (RelaysBar.jsx).
// Picking relays by hand ends the visit. Apple twins: Models/Groups/RelayVisitedFeed.swift, RelayFeedVisit.swift.
import { loadRelaysFeed, relaysFeedUrl, saveRelaysFeed } from "./relays-feed.js"

const KEY = "nv-relay-feed-visit"
const read = storage => { try { const v = JSON.parse(storage?.getItem(KEY) ?? "null"); return v && typeof v === "object" && Array.isArray(v.before) ? v : null } catch { return null } }

let fresh = false // opened by a tap, and not on screen yet
/** Once after "Open": the feed starts at its top, where the bar says which feed it is. */
export const takeFreshVisit = () => { const yes = fresh; fresh = false; return yes }

/** The visit the Relays feed is on, if this account still reads only that address: { me, url, title, before }. */
export function feedVisit(me, picked, storage = globalThis.localStorage) {
  const v = read(storage)
  return v && me && v.me === me && picked.length === 1 && picked[0] === v.url ? v : null
}
/** Points the Relays feed at `address`. Going from feed to feed still leads back to your own relays. False when that
 *  isn't an address it can read. */
export function openFeedVisit(me, address, title, storage = globalThis.localStorage) {
  const url = relaysFeedUrl(address)
  if (!me || !url) return false
  const set = loadRelaysFeed(me, storage), before = feedVisit(me, set.selected, storage)?.before ?? set.selected
  try { storage?.setItem(KEY, JSON.stringify({ me, url, title, before })) } catch { return false } // no way back: leave the pick alone
  saveRelaysFeed(me, { ...set, selected: [url] }, storage)
  fresh = true
  return true
}
/** Back to the relays you had picked. */
export function endFeedVisit(me, storage = globalThis.localStorage) {
  const set = loadRelaysFeed(me, storage), v = feedVisit(me, set.selected, storage)
  if (v) saveRelaysFeed(me, { ...set, selected: v.before }, storage)
  try { storage?.removeItem(KEY) } catch {}
}
