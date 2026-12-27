// When the extra relays are checked (dm-extra-relays.js): once the app is open, each time the tab is back on screen, and
// when the well-known relays are switched on. Leaving the screen stops a check. Never on a timer, never in the background.
import { onWellKnown } from "./dm-extra-switch.js"

/** The normal inbox connects first. */
export const START_MS = 3000

/** `check({ signal })` runs one check. -> stop() */
export function startExtraChecks(check, { doc = globalThis.document, startMs = START_MS } = {}) {
  let ctl = null, timer = null, again = false, stopped = false
  const hidden = () => doc?.visibilityState === "hidden"
  const soon = ms => { if (stopped || hidden()) return; clearTimeout(timer); timer = setTimeout(begin, ms) }
  async function begin() {
    if (stopped || hidden()) return
    if (ctl) { again = true; return }
    const mine = ctl = new AbortController()
    try { await check({ signal: mine.signal }) } catch {}
    ctl = null
    if (again) { again = false; soon(0) }
  }
  const leave = () => { clearTimeout(timer); again = false; ctl?.abort() }
  const seen = () => (hidden() ? leave() : soon(startMs))
  const off = onWellKnown(on => { if (on) soon(0) })
  doc?.addEventListener?.("visibilitychange", seen)
  soon(startMs)
  return () => { stopped = true; leave(); off(); doc?.removeEventListener?.("visibilitychange", seen) }
}
