// Incremental scans for nostrvault.app/stats: when each candidate's notes were last read, so a daily run reads only
// what is new. Pure functions, no network. Tested by test/scanned.test.mjs.
//
// scanned.json (next to posters.json, gitignored, never published) maps a public key to the unix time of the last
// scan that read that key's notes in full up to then. A key with no entry is read from SINCE.

import { nvPlatform, isE2eTestNote } from "./count.mjs"

/** How far before a key's last scan the next one starts: notes reach relays late, and clocks differ. */
export const OVERLAP = 6 * 3600

const DAY = 86400

export const scannedFromJson = obj => new Map(Object.entries(obj ?? {}).filter(([k, v]) => /^[0-9a-f]{64}$/.test(k) && Number.isFinite(v)))
export const scannedToJson = scanned => Object.fromEntries(scanned)

/**
 * The filters to read: [{ since, authors }], `batch` authors each. A key never scanned reads from `sinceAll`; a
 * key scanned at t reads from t - OVERLAP, rounded down to the day so keys scanned on the same run share filters.
 */
export function planBatches(pool, scanned, sinceAll, batch = 100) {
  const bySince = new Map()
  for (const pk of pool) {
    const t = scanned.get(pk)
    const since = t ? Math.max(sinceAll, Math.floor((t - OVERLAP) / DAY) * DAY) : sinceAll
    if (!bySince.has(since)) bySince.set(since, [])
    bySince.get(since).push(pk)
  }
  const out = []
  for (const since of [...bySince.keys()].sort((a, b) => a - b)) {
    const authors = bySince.get(since)
    for (let i = 0; i < authors.length; i += batch) out.push({ since, authors: authors.slice(i, i + batch) })
  }
  return out
}

/**
 * The keys a run may mark as scanned at `now`: those whose filter every relay that passed the run's gate answered
 * (a relay that failed the whole run, like a rate-limited one, doesn't hold them back). `reads` is
 * [{ authors, answered: [relay] }] for every finished filter.
 */
export function markScanned(scanned, reads, healthy, now) {
  const next = new Map(scanned)
  for (const { authors, answered } of reads) {
    if (healthy.every(r => answered.includes(r))) for (const pk of authors) next.set(pk, now)
  }
  return next
}

/**
 * Poster records for keys read only since their last scan (`partial`, with the `since` each was read from). A key
 * that was a poster keeps its old counts and adds the tagged notes newer than its old `last` (the overlap re-reads
 * older ones, which are already counted). A key with no record gets one from its new notes, as a full read would.
 * Returns Map pubkey -> record, only for partial keys that have a record afterwards.
 */
export function addNewNotes(previous, events, partial) {
  const seen = new Set()
  const out = new Map()
  for (const ev of events) {
    if (!ev || seen.has(ev.id) || !partial.has(ev.pubkey) || isE2eTestNote(ev)) continue
    const platform = nvPlatform(ev)
    if (!platform) continue
    seen.add(ev.id)
    const old = previous.get(ev.pubkey)
    if (old && ev.created_at <= old.last) continue
    const rec = out.get(ev.pubkey) ?? (old ? { first: old.first, last: old.last, notes: { ...old.notes } } : { first: ev.created_at, last: ev.created_at, notes: {} })
    rec.first = Math.min(rec.first, ev.created_at)
    rec.last = Math.max(rec.last, ev.created_at)
    rec.notes[platform] = (rec.notes[platform] ?? 0) + 1
    out.set(ev.pubkey, rec)
  }
  return out
}
