// Are the signed-in account's own posts still coming into this browser? True while a first sign-in fills the vault
// (vault-ready.js prepareVault, which "Open now" leaves running) and while the setup import runs, in this tab or
// another, or waits to be picked up after a reload (import-jobs.js). The Vault search says "still loading" instead of
// "nothing matches" until then (vault-search-session.js).
// It always ends: a job a closed tab left "running", or a relay that never answers, counts for QUIET_MS after the last
// of your posts came in, and no longer. A post that comes later still shows.
import { loadJobs, onImportJobs } from "./import-jobs.js"
import { onSaved } from "./vault-saved.js"

export const QUIET_MS = 60_000
const fills = new Map() // pubkey -> how many first fills run here
const waits = new Map() // pubkey -> { run, at }: the run this page waits on, and when it last showed life
const listeners = new Set()
const tell = () => { for (const cb of listeners) cb() }

/** A first sign-in's fill has started. -> call it when your own posts are in. */
export function ownFillStarted(pubkey) {
  let over = false
  fills.set(pubkey, (fills.get(pubkey) ?? 0) + 1)
  tell()
  return () => { if (over) return; over = true; fills.set(pubkey, fills.get(pubkey) - 1); tell() }
}

/** What is running for `pubkey`: a name that changes with each run, or "" for nothing. */
function running(pubkey, storage) {
  if (fills.get(pubkey) > 0) return "fill"
  const setup = loadJobs(pubkey, storage).jobs.find(j => j.name === "setup")
  return setup?.status === "running" ? `setup ${setup.started_at}` : ""
}

/**
 * Watches one account's own posts loading. `on({ ended })` runs when the answer may have changed; `ended`: a run
 * finished, so everything it brought is stored. -> { loading(), stop() }
 */
export function watchOwnPosts(pubkey, on, { storage = globalThis.localStorage, now = () => Date.now(), quietMs = QUIET_MS, online = () => globalThis.navigator?.onLine !== false } = {}) {
  let timer = null, was = ""
  const left = () => {
    const run = running(pubkey, storage)
    if (!run) { waits.delete(pubkey); return 0 }
    if (waits.get(pubkey)?.run !== run) waits.set(pubkey, { run, at: now() })
    return Math.max(0, waits.get(pubkey).at + quietMs - now())
  }
  const arm = () => {
    clearTimeout(timer)
    const ms = left()
    timer = ms ? setTimeout(() => { if (!left()) on({ ended: false }); else arm() }, ms) : null
    timer?.unref?.() // node (the tests) only
  }
  const look = () => {
    const run = running(pubkey, storage), ended = !!was && !run
    if (run === was) return
    was = run
    arm()
    on({ ended })
  }
  was = running(pubkey, storage)
  arm()
  listeners.add(look)
  const offJobs = onImportJobs(look)
  const offSaved = onSaved((route, ev) => { const w = waits.get(pubkey); if (w && ev?.pubkey === pubkey) w.at = now() })
  return {
    loading: () => online() && left() > 0,
    stop() { clearTimeout(timer); listeners.delete(look); offJobs(); offSaved() },
  }
}
