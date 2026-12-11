// "Also look on public relays (Primal, Snort, btcforplebs)": the user's choice for the follows who have no relay list
// (Logen, Following missing-notes fix 6b349b81 / a2e2e9de). On by default (Logen 2026-12-11): the Following feed reads
// those follows from DEFAULT_RELAYS too, as their profile does (feed-outbox-plan.js outboxPlan). Off: from your relays
// alone. Settings › Feed changes it. Stored on this device, never published. The same words as the iPhone/Mac and
// Android apps.

const KEY = "nv-public-fallback" // "0" off, anything else on
// Once (2026-12-11): turned on for everyone, whatever the old one-time card's answer was. Turned off later, it stays off.
const ON_V1 = "nv-public-fallback-on-v1"

export const PUBLIC_FALLBACK_LABEL = "Also look on public relays (Primal, Snort, btcforplebs)"
export const PUBLIC_FALLBACK_NOTE = "For people you follow who have no relay list. Off: their notes come only from your relays."

const listeners = new Set()
const raw = storage => {
  try {
    if (storage && storage.getItem(ON_V1) !== "1") { storage.setItem(KEY, "1"); storage.setItem(ON_V1, "1") }
    return storage?.getItem(KEY) ?? null
  } catch { return null }
}

export const publicFallbackOn = (storage = globalThis.localStorage) => raw(storage) !== "0"

export function setPublicFallback(on, storage = globalThis.localStorage) {
  try { storage?.setItem(KEY, on ? "1" : "0"); storage?.setItem(ON_V1, "1") } catch {}
  for (const cb of listeners) try { cb(!!on) } catch {}
}

/** Calls `cb(on)` when the setting changes in this tab or another. -> unsubscribe */
export function onPublicFallback(cb) {
  listeners.add(cb)
  const storageEvent = e => { if (e.key === KEY || e.key === null) cb(publicFallbackOn()) }
  globalThis.addEventListener?.("storage", storageEvent)
  return () => { listeners.delete(cb); globalThis.removeEventListener?.("storage", storageEvent) }
}
