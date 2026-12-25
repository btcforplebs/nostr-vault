import { naddrEncode } from "nostr-tools/nip19"

const bytes = s => new TextEncoder().encode(s).length

/** The naddr for `{ kind, pubkey, identifier, relays }`, or null when the id can't be written in one: its length has one
 *  byte, so a longer id gave the address of something else, and a very long one threw while the page was being drawn.
 *  Anyone can publish such an id. Relay hints too long are left out. */
export function naddrOf({ relays = [], ...a }) {
  if (bytes(a.identifier) > 255) return null
  try { return naddrEncode({ ...a, relays: relays.filter(r => bytes(r) <= 255) }) } catch { return null }
}
