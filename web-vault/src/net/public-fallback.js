// "Also look on public relays (Primal, Snort, btcforplebs)": the user's choice for the follows who have no relay list
// (Logen, Following missing-notes fix 6b349b81 / a2e2e9de). Off by default: the Following feed reads those follows from
// your relays alone. On: from DEFAULT_RELAYS too, as their profile does (feed-outbox-plan.js outboxPlan). Following asks
// once with a card (PublicFallbackCard.jsx); the answer is saved here, and Settings › Feed can change it. Stored on this
// device, never published. The same words as the iPhone/Mac and Android apps.

const KEY = "nv-public-fallback" // "1" on, "0" off (asked, said Not now or turned off), missing: never asked

export const PUBLIC_FALLBACK_LABEL = "Also look on public relays (Primal, Snort, btcforplebs)"
export const PUBLIC_FALLBACK_NOTE = "For people you follow who have no relay list. Off: their notes come only from your relays."
/** The card's question for `n` follows with no relay list. */
export const publicFallbackAsk = n => `${n} ${n === 1 ? "person you follow has" : "people you follow have"} no relay list. Look for their notes on public relays?`

const listeners = new Set()
const raw = storage => { try { return storage?.getItem(KEY) ?? null } catch { return null } }

export const publicFallbackOn = (storage = globalThis.localStorage) => raw(storage) === "1"
/** Has the user answered (the card or the setting)? Then the card doesn't show again. */
export const publicFallbackAnswered = (storage = globalThis.localStorage) => raw(storage) !== null

export function setPublicFallback(on, storage = globalThis.localStorage) {
  try { storage?.setItem(KEY, on ? "1" : "0") } catch {}
  for (const cb of listeners) try { cb(!!on) } catch {}
}

/** Calls `cb(on)` when the setting changes in this tab or another. -> unsubscribe */
export function onPublicFallback(cb) {
  listeners.add(cb)
  const storageEvent = e => { if (e.key === KEY || e.key === null) cb(publicFallbackOn()) }
  globalThis.addEventListener?.("storage", storageEvent)
  return () => { listeners.delete(cb); globalThis.removeEventListener?.("storage", storageEvent) }
}
