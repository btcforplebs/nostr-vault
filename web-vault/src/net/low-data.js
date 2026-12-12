// Low data (NV 3.5 media engine, Logen 84f52f3e; plan RESEARCH/NV_MEDIA_ENGINE_WEB_PLAN_2026_12_12.md): fewer bytes on
// a slow or metered link. Settings › Media & Cache › Low Data: Auto, On or Off, kept in this browser.
// - Auto: the browser says the link is slow or metered: Save-Data, an effective type of 3g or slower, or a cellular
//   connection (Network Information API). Safari and Firefox don't expose it, so on an iPhone the switch is the only
//   way in (Logen Q3).
// - What it changes is in media-policy.js (the same rules as the Apple and Android apps).
// Read as each picture or video mounts; onLowData() tells the long-lived parts (background sync) when it flips.

const KEY = "media.lowData"
export const LOW_DATA_MODES = ["auto", "on", "off"]
const SLOW = new Set(["slow-2g", "2g", "3g"])

/** The chosen mode: "auto" (the default), "on" or "off". */
export function lowDataMode(storage = globalThis.localStorage) {
  try { const v = storage?.getItem?.(KEY); return LOW_DATA_MODES.includes(v) ? v : "auto" } catch { return "auto" }
}

export function setLowDataMode(mode, storage = globalThis.localStorage) {
  if (!LOW_DATA_MODES.includes(mode)) return
  try { storage?.setItem?.(KEY, mode) } catch {}
  tell()
}

/** Does the browser say this link is slow or metered? `connection`: navigator.connection (tests pass their own). */
export function meteredLink(connection = globalThis.navigator?.connection) {
  if (!connection) return false
  return !!connection.saveData || SLOW.has(connection.effectiveType) || connection.type === "cellular"
}

/** Is Low data on now? */
export function lowDataOn(connection = globalThis.navigator?.connection, storage = globalThis.localStorage) {
  const m = lowDataMode(storage)
  return m === "on" || (m === "auto" && meteredLink(connection))
}

/** Background work slows down in Low data (plan §2.7): `normal` ms, or `low` ms while it is on. Read each time. */
export const paced = (normal, low) => (lowDataOn() ? low : normal)

// ---- Change listeners (the switch, or the connection changing under Auto) ----
const listeners = new Set()
let last = null, hooked = false
function tell() {
  const now = lowDataOn()
  if (now === last) return
  last = now
  for (const f of [...listeners]) { try { f(now) } catch {} }
}

/** Call `f(on)` whenever Low data turns on or off. -> unsubscribe. */
export function onLowData(f) {
  if (last === null) last = lowDataOn()
  if (!hooked) {
    hooked = true
    try { globalThis.navigator?.connection?.addEventListener?.("change", tell) } catch {}
  }
  listeners.add(f)
  return () => listeners.delete(f)
}
