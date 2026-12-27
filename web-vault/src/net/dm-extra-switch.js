// "Check well-known relays": the one switch for asking relays the person never chose for their messages
// (PLANS/NV_EXTRA_RELAYS_RULE_2026_12_27.md, Logen: an option, off by default). One per browser, for every account.
// Only a stored "1" is on: missing, unreadable or anything else is off.
const KEY = "nv-well-known-relays"

/** Best first. Each answered an ask for messages without a sign-in on 2026-12-27. nos.lol is only read here, and is
 *  never a default anywhere. The same list as haven-go/extra_relays.go extraRelaysWellKnown. */
export const WELL_KNOWN = ["wss://relay.primal.net", "wss://relay.btcforplebs.com", "wss://relay.snort.social", "wss://relay.nos.social",
  "wss://relay.ditto.pub", "wss://nos.lol", "wss://nostr.bitcoiner.social", "wss://nostr.mom", "wss://offchain.pub"]
export const WELL_KNOWN_LABEL = "Check well-known relays for messages"
export const WELL_KNOWN_NOTE = "When you open the app, Vault also looks for your messages on these relays. They can see your internet address and that it checks messages for your account, but not what the messages say. Old-style messages show who wrote to whom."

const listeners = new Set()
let turnedOff = false // here, though the browser may not have saved it: off is off at once

export function wellKnownOn(storage = globalThis.localStorage) {
  try { return !turnedOff && storage?.getItem(KEY) === "1" } catch { return false }
}
const tell = on => { for (const cb of [...listeners]) try { cb(on) } catch {} }

/** -> whether it was saved. On only counts once it is; off counts either way, and stops what is being asked. */
export function setWellKnown(on, storage = globalThis.localStorage) {
  let saved = false
  try {
    if (on) storage.setItem(KEY, "1"); else storage.removeItem(KEY)
    saved = (storage.getItem(KEY) === "1") === !!on
  } catch {}
  turnedOff = !on && !saved
  tell(wellKnownOn(storage))
  return saved
}

/** `cb(on)` when it is changed, here or in another tab. -> unsubscribe */
export function onWellKnown(cb, target = globalThis) {
  const other = e => { if (e.key === KEY || e.key === null) cb(wellKnownOn()) }
  listeners.add(cb)
  target.addEventListener?.("storage", other)
  return () => { listeners.delete(cb); target.removeEventListener?.("storage", other) }
}
