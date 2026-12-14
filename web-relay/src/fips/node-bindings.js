// Fetches the owners' FIPS Node bindings (owners.js nodeOfBinding) from the finder relays the apps publish them to,
// and keeps the newest per owner. The page only reads: it never signs a binding.
import { SimplePool } from "nostr-tools/pool"
import { NODE_BINDING_KIND, NODE_BINDING_D, ownersWithBoundNodes } from "./owners.js"

// The apps' default finder relays (FipsMeshSettings.DEFAULT_FINDER_RELAYS, MeshDevicesLogic.defaultFinderRelays).
export const FINDER_RELAYS = ["wss://relay.nostr.net", "wss://nostr.bitcoiner.social", "wss://relay.btcforplebs.com"]

/**
 * Watches the owners' bindings. `onChange(allowed)` gets the owners plus their bound node keys each time that set
 * changes. Returns { allowed(), close() }; allowed() starts as the owners alone. It dials the relays at once, so the
 * panel calls it only on Start mesh (panel.js); close() more than once is a no-op.
 */
export function watchNodeBindings({ owners, account, relays = FINDER_RELAYS, onChange = () => {}, pool = new SimplePool() }) {
  const events = []
  let allowed = new Set(owners)
  if (!owners.size) return { allowed: () => allowed, close() {} }
  const sub = pool.subscribeMany(relays, { kinds: [NODE_BINDING_KIND], authors: [...owners], "#d": [NODE_BINDING_D] }, {
    onevent(ev) {
      events.push(ev)
      const next = ownersWithBoundNodes(owners, events, { account })
      if (next.size !== allowed.size || [...next].some(k => !allowed.has(k))) {
        allowed = next
        onChange(allowed)
      }
    },
  })
  let open = true
  return { allowed: () => allowed, close: () => { if (open) { open = false; sub.close() } } }
}
