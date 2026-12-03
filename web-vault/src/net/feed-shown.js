// Has a feed drawn notes yet in this tab? The new-account tour waits for it (main.jsx), so the first thing a new user
// sees is notes, not a tour card over an empty or failed feed (Logen go ee12548d, RESEARCH/NV_FIRST_RUN_WEB_2026_12_03.md).
let shown = false
const listeners = new Set()
export const feedShown = () => shown
export const markFeedShown = () => { if (shown) return; shown = true; listeners.forEach(fn => { try { fn() } catch {} }) }
/** `fn()` once notes have shown (at once if they already have). -> unsubscribe */
export const onFeedShown = fn => { if (shown) { fn(); return () => {} } listeners.add(fn); return () => listeners.delete(fn) }
/** Tests only. */
export const _resetFeedShown = () => { shown = false; listeners.clear() }
