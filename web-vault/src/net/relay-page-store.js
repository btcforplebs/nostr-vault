// What this browser knows about group relays: each one's info page, for its name and picture, and the services its page
// found (relay-page-checks.js), good for a day. Nothing is asked here. Apple twin: Services/Groups/RelayPageStore.swift.
const KEY = "nv-relay-pages"
export const KEPT_MS = 24 * 60 * 60_000
export const MAX_KEPT = 40

const readAll = storage => {
  try { const v = JSON.parse(storage?.getItem(KEY) ?? "null"); return v && typeof v === "object" && !Array.isArray(v) ? v : {} } catch { return {} }
}
const entryOf = (relay, storage) => { const all = readAll(storage); return Object.hasOwn(all, relay) ? all[relay] : null }
function save(relay, entry, storage) {
  const all = Object.entries({ ...readAll(storage), [relay]: entry }).sort((a, b) => (b[1]?.usedAt ?? 0) - (a[1]?.usedAt ?? 0)).slice(0, MAX_KEPT)
  try { storage?.setItem(KEY, JSON.stringify(Object.fromEntries(all))) } catch {}
}

export const keptInfo = (relay, storage = globalThis.localStorage) => entryOf(relay, storage)?.info ?? null
/** The services found within the last day: { services, feeds }, or null. */
export function keptAnswer(relay, now = Date.now(), storage = globalThis.localStorage) {
  const e = entryOf(relay, storage), age = now - (e?.checkedAt ?? NaN)
  return e?.answer && age >= 0 && age < KEPT_MS ? e.answer : null
}
/** The relay's info page came in (relay-page.js relayInfo), from its group connection or its page. */
export function keepInfo(relay, info, now = Date.now(), storage = globalThis.localStorage) {
  if (!info) return
  const e = entryOf(relay, storage)
  if (e && now - e.usedAt < KEPT_MS && JSON.stringify(e.info) === JSON.stringify(info)) return
  save(relay, { ...e, info, usedAt: now }, storage)
}
export function keepAnswer(relay, answer, now = Date.now(), storage = globalThis.localStorage) {
  const e = entryOf(relay, storage)
  if (e) save(relay, { ...e, answer, checkedAt: now, usedAt: now }, storage)
}
