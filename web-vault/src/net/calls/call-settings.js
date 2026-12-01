// Calls: the two settings Logen asked for (Settings › Calls), kept per browser.
// - Ring for: how long an outgoing call rings before it gives up, and an incoming one rings before it counts as
//   missed. NIP-AC's 60 s by default.
// - Ignore call signals older than: a call signal whose created_at is older than this is dropped, so an old offer a
//   relay hands over on reconnect never rings. NIP-AC's MUST is 20 s, the default.
const RING = "nv-call-ring-s"
const STALE = "nv-call-stale-s"
export const RING_DEFAULT = 60
export const STALE_DEFAULT = 20
export const RING_CHOICES = [30, 45, 60, 90, 120]
export const STALE_CHOICES = [20, 30, 45, 60]
const RING_RANGE = [15, 180]
const STALE_RANGE = [10, 120]

const read = (storage, key, def, [lo, hi]) => {
  let v = NaN
  try { v = Number(storage?.getItem(key)) } catch {}
  return Number.isFinite(v) && v >= lo && v <= hi ? Math.round(v) : def
}
const write = (storage, key, s, [lo, hi]) => {
  const v = Math.round(Number(s))
  try { if (Number.isFinite(v) && v >= lo && v <= hi) storage?.setItem(key, String(v)); else storage?.removeItem(key) } catch {}
}

export const ringSeconds = (storage = globalThis.localStorage) => read(storage, RING, RING_DEFAULT, RING_RANGE)
export const staleSeconds = (storage = globalThis.localStorage) => read(storage, STALE, STALE_DEFAULT, STALE_RANGE)
export function setRingSeconds(s, storage = globalThis.localStorage) { write(storage, RING, s, RING_RANGE); return ringSeconds(storage) }
export function setStaleSeconds(s, storage = globalThis.localStorage) { write(storage, STALE, s, STALE_RANGE); return staleSeconds(storage) }
/** Both, as the call machine reads them at the moment it needs them (a change applies to the next call). */
export const callSettings = (storage = globalThis.localStorage) => ({ ringSeconds: ringSeconds(storage), staleSeconds: staleSeconds(storage) })
