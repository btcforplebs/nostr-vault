// Settings › Appearance › Buttons › Solid Buttons (Logen 2026-12-15, the iPhone's SolidChrome.swift). Off by default.
// On, the glassy chrome (top bar pills, the tab bar, menus, floating buttons, the desktop's sticky bars) drops the
// see-through blur for an opaque fill with a crisp edge and a soft shadow: white on Light's paper, a raised grey on
// black. Kept in this browser under the iPhone's key (`solidButtons`). The page carries it as
// <html data-buttons="solid">, which styles/solid-buttons.css keys on; public/theme-boot.js sets it before paint.

export const SOLID_BUTTONS_KEY = "solidButtons"

/** The saved choice: only "1" or "true" is on, anything else (nothing saved, blocked storage) is off. */
export function solidButtons(storage = globalThis.localStorage) {
  try {
    const v = storage?.getItem?.(SOLID_BUTTONS_KEY)
    return v === "1" || v === "true"
  } catch { return false }
}

/** Puts the choice on the page: data-buttons="solid" on <html>, nothing when off. */
export function paintSolidButtons(on, doc = globalThis.document) {
  if (!doc?.documentElement) return
  if (on) doc.documentElement.dataset.buttons = "solid"
  else delete doc.documentElement.dataset.buttons
}

export function setSolidButtons(on, storage = globalThis.localStorage, doc = globalThis.document) {
  const v = !!on
  try { storage?.setItem?.(SOLID_BUTTONS_KEY, v ? "1" : "0") } catch {}
  paintSolidButtons(v, doc)
}

/** At startup: paints the saved choice, and follows another tab changing it. */
export function startSolidButtons(win = globalThis) {
  paintSolidButtons(solidButtons(win?.localStorage), win?.document)
  win?.addEventListener?.("storage", e => { if (e.key === SOLID_BUTTONS_KEY) paintSolidButtons(solidButtons(win?.localStorage), win?.document) })
}
