// A private message's outer event (NIP-59, kind 1059) is dated up to two days before it was sent, so its date says
// nothing about when it reached a relay. nostr-tools asks a REQ again after a reconnect from the date of the last event
// it brought, plus one second: every message whose wrap is dated earlier than that was never asked for, and never shown
// (RESEARCH/NV_MESSAGES_MISSING_2026_12_27: a relay gone for a second lost every NIP-17 after it). The same happens to a
// tab whose sockets were put down while it was hidden (hidden-sockets.js). So a REQ for wraps is asked again from
// WRAP_WINDOW before that date. What comes twice is skipped by id.

/** Two days, and an hour for clocks. */
export const WRAP_WINDOW = 2 * 86400 + 3600
const WRAP = 1059
const wantsWraps = f => !f?.kinds || f.kinds.includes(WRAP)

/** Makes `sub` (a nostr-tools Subscription) go back WRAP_WINDOW when it is asked again. nostr-tools reads `lastEmitted`
 *  only for that, and to raise it. Other subscriptions are left as they are. */
export function reachBack(sub, filters, clock = () => Math.floor(Date.now() / 1000)) {
  if (!sub || !(filters ?? []).some(wantsWraps)) return sub
  let last = sub.lastEmitted
  Object.defineProperty(sub, "lastEmitted", {
    configurable: true, enumerable: true,
    get: () => (last ? Math.max(1, last - WRAP_WINDOW) : last),
    set: at => { last = Math.max(last ?? 0, Math.min(at, clock())) }, // a wrap dated ahead of us doesn't move it past now
  })
  return sub
}
