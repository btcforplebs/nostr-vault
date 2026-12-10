// Napplets in the app's own screens (plan NV_WEB_ONE_PLAN.md step 11): on for everyone on the desktop layout, off on
// the phone layout and a narrow window, which keep today's screens (Logen's call 5). There is no switch any more: the
// layout decides. main.jsx sets it on every render, before any screen reads it.
const OLD_KEY = "nv-napplets" // the old preview tick, cleared
let desk = false

/** Built with the desktop napplets on? Off in every vite build, the site's and NV for Linux's (Logen 2026-12-10: dropped
 *  for now, revisited later): the desktop layout keeps the phone's own screens, as before step 11. vite.config.js defines
 *  __NV_DESK_NAPPLETS__; only NV_DESK_NAPPLETS=1 at build time turns them on. Undefined (unit tests, no vite) is on, so the
 *  kept napplet code stays tested. */
export const DESK_NAPPLETS = typeof __NV_DESK_NAPPLETS__ === "undefined" || __NV_DESK_NAPPLETS__ !== false

/** Whether the screens are the napplets: true while the desktop layout is showing, in a build with them on. */
export const nappletsOn = () => desk
/** main.jsx: the layout of this render (desktop or not). `built`: the build's switch, DESK_NAPPLETS. */
export const setDeskLayout = (on, built = DESK_NAPPLETS) => { desk = !!on && built }

/** The old preview switch is gone: a stored tick is cleared, and ?napplets=1 / ?napplets=0 in an old bookmark is taken
 *  out of the address without changing anything. Returns true when it took one out. */
export function forgetOldSwitch(loc = globalThis.location, store = globalThis.localStorage, hist = globalThis.history) {
  try { store?.removeItem(OLD_KEY) } catch {}
  let url
  try { url = new URL(loc.href) } catch { return false }
  if (!url.searchParams.has("napplets")) return false
  url.searchParams.delete("napplets")
  try { hist?.replaceState(hist.state, "", url.pathname + url.search + url.hash) } catch {}
  return true
}
