// A follow tapped while the user's own write relays aren't known here (account.relays.listed empty) looks their relay
// list (kind 10002) up first, as iOS does (OwnRelayListRefresh, #3451; Logen 2026-12-10, beaaaac2). Sign-in reads the
// account with a short grace (sync.js accountQuery), so a 10002 that only a slower relay sent landed in the vault later
// and the page kept "no relays" for the whole visit: every follow was refused with "your own relays aren't known" for an
// account whose 10002 names four write relays. Only a list confirmed missing, or one with no usable write relay, is
// "no relay list"; relays that don't answer are asked again a little later.
import { verifyEvent } from "nostr-tools/pure"
import { relayLists, isLoopback, uniq, PROFILE_RELAYS } from "./pool.js"

/** The profile indexes asked besides the user's write relays: they keep relay lists (iOS OwnRelayListRefresh.indexers). */
export const INDEXERS = ["wss://purplepag.es", "wss://user.kindpag.es"]
/** How far ahead of this clock a 10002 may be dated and still count (follows.js MAX_SKEW). */
const MAX_SKEW = 15 * 60
const ASK_MS = 4000
/** Waits before the 2nd and 3rd lookups when not every relay answered (iOS FollowSendRetry.delay's first steps). */
export const RETRY_MS = [3000, 6000]

const now = () => Math.floor(Date.now() / 1000)
const verifiedCopy = ({ id, pubkey, created_at, kind, tags, content, sig }) => verifyEvent({ id, pubkey, created_at, kind, tags, content, sig })

/** The newest 10002 by `pubkey` among `evs` dated before now + MAX_SKEW (ties: the lower id). */
function newestList(evs, pubkey, at = now()) {
  let best
  for (const ev of evs) {
    if (ev?.kind !== 10002 || ev.pubkey !== pubkey || ev.created_at >= at + MAX_SKEW) continue
    if (!best || ev.created_at > best.created_at || (ev.created_at === best.created_at && ev.id < best.id)) best = ev
  }
  return best
}

/**
 * What a lookup says (iOS OwnRelayListRefresh.outcome):
 *  - "found": a list with a usable write relay (not loopback; dead hosts are already out of relayLists' `listed`);
 *  - "none": the newest list names no usable write relay, or every relay asked answered and none had a list;
 *  - "unknown": no list found and not every relay answered: one that didn't may hold it.
 */
export function outcome(list, { asked, answered }) {
  if (list) return relayLists(list).listed.some(u => !isLoopback(u)) ? "found" : "none"
  return asked > 0 && answered >= asked ? "none" : "unknown"
}

/**
 * One lookup of `pubkey`'s newest 10002: this browser's vault first (a late sign-in answer may already be there), then
 * `relays` (the write relays in use) plus the profile indexes. A signed list found on the network is saved to the vault,
 * so ctx.reloadAccount() then reads it as the account's relays. `ask(url, filter, ms)` -> { events, answered }
 * (follows.js askRelay). -> { outcome, event, relays: relayLists(event) when found }
 */
export async function lookupOwnRelayList({ vault, pubkey, relays = [], ask, ms = ASK_MS }) {
  const filter = { kinds: [10002], authors: [pubkey] }
  const held = newestList(await vault.outbox.query(filter).catch(() => []), pubkey)
  if (held && outcome(held, {}) === "found") return { outcome: "found", event: held, relays: relayLists(held) }
  const urls = uniq([...relays, ...INDEXERS, ...PROFILE_RELAYS])
  const replies = await Promise.all(urls.map(url => ask(url, filter, ms).catch(() => ({ events: [], answered: false }))))
  const net = replies.flatMap(r => r.events ?? []).filter(ev => ev?.kind === 10002 && ev.pubkey === pubkey && verifiedCopy(ev))
  const event = newestList([...net, ...(held ? [held] : [])], pubkey)
  const said = outcome(event, { asked: urls.length, answered: replies.filter(r => r.answered).length })
  if (event && event !== held) {
    // A save Haven refuses or doesn't answer still lets this follow go on with the list; the next sign-in reads it again.
    await vault.outbox.event(event).catch(() => {})
  }
  return { outcome: said, event, relays: said === "found" ? relayLists(event) : null }
}

/**
 * lookupOwnRelayList until it says "found" or "none", waiting RETRY_MS between tries; "unknown" after the last try.
 * `sleep` is for tests.
 */
export async function refreshOwnRelays(opts, { waits = RETRY_MS, sleep = ms => new Promise(r => setTimeout(r, ms)) } = {}) {
  let got = await lookupOwnRelayList(opts)
  for (const ms of waits) {
    if (got.outcome !== "unknown") break
    await sleep(ms)
    got = await lookupOwnRelayList(opts)
  }
  return got
}
