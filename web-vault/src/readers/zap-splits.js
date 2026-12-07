// Zap splits on a song (NIP-57 Appendix G; Android ZapSplits.kt #3224, iOS ZapSplits.swift): ["zap", <hex pubkey>,
// <relay>, <weight>] tags name who a zap pays instead of the author. Weights are summed and each gets its part; with no
// weights at all everyone gets the same; when only some tags carry one, the rest get nothing. Music tab check
// 2026-12-07 fix 10.
import { decode } from "nostr-tools/nip19"

const HEX64 = /^[0-9a-f]{64}$/

/** The recipients `tags` name, one per pubkey (weights added), weight above 0 only. [] means pay the author.
 *  -> [{ pubkey, relay, weight }] */
export function parseZapSplits(tags) {
  const raw = (tags ?? []).filter(t => Array.isArray(t) && t[0] === "zap" && HEX64.test(String(t[1] ?? "").trim().toLowerCase()))
  if (!raw.length) return []
  const weights = raw.map(t => { const w = Number(String(t[3] ?? "").trim()); return t[3] != null && String(t[3]).trim() !== "" && Number.isFinite(w) && w >= 0 ? w : null })
  const anyWeight = weights.some(w => w != null)
  const merged = new Map()
  raw.forEach((t, i) => {
    const pubkey = String(t[1]).trim().toLowerCase()
    const weight = anyWeight ? weights[i] ?? 0 : 1
    const relay = /^wss?:\/\//.test(String(t[2] ?? "").trim()) ? String(t[2]).trim() : null
    const had = merged.get(pubkey)
    merged.set(pubkey, had ? { ...had, relay: had.relay ?? relay, weight: had.weight + weight } : { pubkey, relay, weight })
  })
  return [...merged.values()].filter(s => s.weight > 0)
}

/** `totalSats` over `splits` by weight, in whole sats (largest remainder: what rounding leaves goes one sat at a time
 *  to the biggest leftovers, ties to the earlier tag), so the parts always add up. -> [{ pubkey, relay, sats, percent }] */
export function splitShares(splits, totalSats) {
  const sum = (splits ?? []).reduce((a, s) => a + s.weight, 0)
  if (!splits?.length || !(sum > 0) || !(totalSats > 0)) return []
  const exact = splits.map(s => (totalSats * s.weight) / sum)
  const sats = exact.map(Math.floor)
  let left = totalSats - sats.reduce((a, b) => a + b, 0)
  const order = exact.map((_, i) => i).sort((a, b) => (exact[b] - sats[b]) - (exact[a] - sats[a]) || a - b)
  for (const i of order) { if (left <= 0) break; sats[i]++; left-- }
  return splits.map((s, i) => ({ pubkey: s.pubkey, relay: s.relay, sats: sats[i], percent: (100 * s.weight) / sum }))
}

/** The `zap` tags a song carries for `splits`; a whole weight is written without a decimal point. */
export const zapSplitTags = (splits, defaultRelay) => (splits ?? []).filter(s => s.weight > 0)
  .map(s => ["zap", s.pubkey, s.relay ?? defaultRelay, String(s.weight)])

/** The splits a publish form's rows ({ who: npub or hex, weight: as typed }) say, or the problem to show. A row with
 *  no key yet is ignored; a key named twice adds its weights. -> { splits, error } */
export function splitsFromDraft(rows) {
  const out = new Map()
  for (const row of rows ?? []) {
    const who = String(row.who ?? "").trim().replace(/^nostr:/, "")
    if (!who) continue
    let hex = null
    if (/^npub1/i.test(who)) { try { const d = decode(who.toLowerCase()); if (d.type === "npub") hex = d.data } catch {} }
    else if (HEX64.test(who.toLowerCase())) hex = who.toLowerCase()
    if (!hex) return { splits: [], error: `"${who}" isn't an npub.` }
    const w = Number(String(row.weight ?? "").trim())
    if (!Number.isFinite(w) || w <= 0) return { splits: [], error: "Each payee needs a weight above 0." }
    out.set(hex, (out.get(hex) ?? 0) + w)
  }
  return { splits: [...out].map(([pubkey, weight]) => ({ pubkey, relay: null, weight })), error: null }
}

/** "60%" or "33.3%". */
export function percentLabel(percent) {
  const r = Math.round(percent * 10) / 10
  return `${Number.isInteger(r) ? r : r.toFixed(1)}%`
}
