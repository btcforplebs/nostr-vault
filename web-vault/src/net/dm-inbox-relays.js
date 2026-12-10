// The relays the user's own DMs are read from, looked up once per RELAY_CACHE_MS. Its own file so the new-message
// watch (components/useDmNotify.js, loaded on every visit) doesn't pull the Messages screen into the boot bundle.
import { DEFAULT_RELAYS, uniq } from "./pool.js"
import { extraRelays, ownDmRelays, needResync, RELAY_CACHE_MS } from "./dms.js"

/** The relays the user's own DMs are read from: their DM inbox list, read list, defaults and this browser's extras. */
export async function inboxRelays(ctx) {
  const { read, write } = ctx.account.relays
  const lookup = uniq([...read, ...write, ...DEFAULT_RELAYS])
  const mine = await ownInbox(ctx.session.pubkey, lookup).catch(() => [])
  return uniq([...mine, ...read, ...DEFAULT_RELAYS, ...extraRelays()])
}

// The own inbox lookup, kept like cachedDmRelays (RELAY_CACHE_MS): the first look settles early (ownDmRelays), later
// ones get the full answer. An inbox relay only a slow relay knew about makes the screens look again (needResync).
const ownLookups = new Map() // pubkey -> { at, full, early }
function ownInbox(pubkey, lookup) {
  const hit = ownLookups.get(pubkey)
  if (hit && Date.now() - hit.at < RELAY_CACHE_MS) return hit.done ? hit.full : hit.early
  const { early, full } = ownDmRelays(pubkey, lookup, { onLater: needResync })
  const entry = { at: Date.now(), early, full, done: false }
  full.then(() => { entry.done = true }, () => { if (ownLookups.get(pubkey) === entry) ownLookups.delete(pubkey) })
  ownLookups.set(pubkey, entry)
  return early
}
