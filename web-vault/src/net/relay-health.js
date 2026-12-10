// Which follow outbox relays to leave out for a while, because they just failed (Following missing-notes fix, shared
// plan item 3: "swap out dead or refusing relays"). A relay that times out, closes the REQ ("rate-limited: slow down",
// "auth-required", "blocked"), or won't connect, even after the sync's one retry, is avoided for AVOID_MS, doubling for
// each failure in a row up to the last step; the outbox plan (feed-outbox-plan.js) then reads its follows from their
// next relay. One good answer clears it. A list of hosts that are always skipped can't tell a relay that is down today
// from one that is back (nos.lol was on it, and answers again), so this is learnt as it goes, per browser.

const KEY = "nv-relay-health"
/** How long a failed relay is left out: the first failure, then each one in a row after it. */
export const AVOID_MS = [30 * 60_000, 2 * 3600_000, 6 * 3600_000]
const KEEP = 200 // relays remembered at most; the oldest failures go first

const read = storage => { try { return JSON.parse(storage?.getItem(KEY) ?? "{}") ?? {} } catch { return {} } }
const write = (storage, all) => {
  const rows = Object.entries(all).sort((a, b) => b[1].at - a[1].at).slice(0, KEEP)
  try { rows.length ? storage?.setItem(KEY, JSON.stringify(Object.fromEntries(rows))) : storage?.removeItem(KEY) } catch {}
}

/** `url` failed (after its retry). Keys are as the outbox plan spells relays (feed-outbox-plan.js outboxKey). */
export function noteRelayFailure(key, { now = Date.now(), storage = globalThis.localStorage } = {}) {
  if (!key) return
  const all = read(storage), was = all[key]
  const n = Math.min((was?.n ?? 0) + 1, AVOID_MS.length)
  all[key] = { n, at: now, until: now + AVOID_MS[n - 1] }
  write(storage, all)
}

/** `url` answered: it is no longer avoided, and its next failure starts the steps again. */
export function noteRelayOk(key, { storage = globalThis.localStorage } = {}) {
  const all = read(storage)
  if (!key || !(key in all)) return
  delete all[key]
  write(storage, all)
}

/** The relays avoided now. -> Set of keys */
export function avoidedRelays({ now = Date.now(), storage = globalThis.localStorage } = {}) {
  const out = new Set()
  for (const [key, v] of Object.entries(read(storage))) if (typeof v?.until === "number" && now < v.until) out.add(key)
  return out
}
