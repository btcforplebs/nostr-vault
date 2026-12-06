// "Boosted by people you follow" (NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md §4): the episodes and shows your
// follows boosted, from Nostr alone. Pure, so node tests load it.
//
// A boost is a NIP-57 zap receipt (kind 9735) with NIP-73 `i`/`k` tags. Fountain's LNURL server signs it, the
// uppercase `P` names the booster, and the `description` holds the booster's signed 9734. The booster also posts a
// kind 1 with the same `i` tags, their message and a `nostr:nevent` that points at the receipt. Apps like Hopp post
// only the kind 1. So:
// - a receipt counts only when its 9734 checks out (notifications.js zapRequest: signature, payee, `P` == signer,
//   amount == invoice) and every podcast ID on the receipt is in that request. `P` alone is the LNURL server's claim,
//   and relay.fountain.fm ignores `#P` filters, so it is checked again here;
// - a kind 1 that points at a counted receipt only adds its message. One with no receipt counts as a boost with no sats;
// - only people you follow count, and only when the gate still lets them in (blocks and mutes apply);
// - boost-bot notes are already gone (podcast-spam.js at ingest). A bot client's receipt is still a real payment by a
//   follow, so it counts (plan §5.2).
//
// row: { key, podcastId, showId, hint, boosters (newest first), sats, latest, messages: [{ pubkey, text }] }
import { decode } from "nostr-tools/nip19"
import { judge, judgeNote, VERDICTS, zapSubject } from "../../net/web-gate.js"
import { zapRequest, zapSats } from "../../net/notifications.js"
import { podcastIdsInTags, podcastValue, sameId } from "./podcast-id.js"
import { isFakeGuid } from "./podcast-spam.js"

export const RECEIPT_KIND = 9735
/** How far back the row looks (plan §5.3: 30 days keeps it "what's hot with my people"). */
export const BOOST_WINDOW_S = 30 * 86400

const HEX64 = /^[0-9a-f]{64}$/
const tagValue = (tags, name) => (Array.isArray(tags) ? tags : []).find(t => Array.isArray(t) && t[0] === name && t[1])?.[1] ?? null

/** One receipt as a boost, or null unless it holds up. -> { id, booster, sats, at, ids: [{ id, hint }], message } */
export function boostReceipt(ev) {
  if (ev?.kind !== RECEIPT_KIND) return null
  const named = String(tagValue(ev.tags, "P") ?? "").toLowerCase()
  if (!HEX64.test(named)) return null
  const req = zapRequest(ev)
  if (!req || req.pubkey.toLowerCase() !== named) return null
  const ids = podcastIdsInTags(ev.tags)
  const asked = podcastIdsInTags(req.tags)
  if (!ids.length || ids.some(x => isFakeGuid(x.id.guid) || !asked.some(y => sameId(x.id, y.id)))) return null
  return { id: ev.id, booster: named, sats: zapSats(ev), at: req.created_at || ev.created_at || 0, ids, message: clean(req.content) }
}

/** The event ids a note's text points at with nostr:nevent / nostr:note. */
export function referencedIds(content) {
  const out = []
  for (const [, ref] of String(content ?? "").matchAll(/nostr:((?:nevent|note)1[02-9ac-hj-np-z]+)/gi)) {
    try {
      const d = decode(ref.toLowerCase())
      const id = d.type === "note" ? d.data : d.type === "nevent" ? d.data.id : null
      if (HEX64.test(id ?? "")) out.push(id)
    } catch { /* not a reference */ }
  }
  return out
}

/** A boost message as words: links and nostr: references taken out. */
export function clean(text) {
  return String(text ?? "").replace(/nostr:[a-z0-9]+/gi, " ").replace(/https?:\/\/\S+/gi, " ").replace(/\s+/g, " ").trim()
}

/** What a boost is about: its first episode, else its show. -> { main, show } with { id, hint } entries, or null */
function aboutOf(ids) {
  const show = ids.find(x => x.id.type === "show") ?? null
  const main = ids.find(x => x.id.type === "episode") ?? show
  return main ? { main, show } : null
}

/**
 * The row's items, most boosters first, then most sats, then newest.
 * `receipts`: kind 9735 events; `notes`: kind 1 events (already past the bot filter); `follows`: hex keys;
 * `gate`: web-gate.js gateWeb. `now`/`windowS`: unix seconds.
 */
export function boostedRows({ receipts = [], notes = [], follows = [], gate, now = Math.floor(Date.now() / 1000), windowS = BOOST_WINDOW_S }) {
  const followSet = new Set(follows.map(f => String(f).toLowerCase()))
  const since = now - windowS
  const boosts = []
  const byReceipt = new Map()
  for (const ev of receipts) {
    const b = boostReceipt(ev)
    if (!b || b.at < since || !followSet.has(b.booster)) continue
    if (judge(zapSubject(ev, zapRequest(ev)), gate) !== VERDICTS.inside) continue
    if (byReceipt.has(b.id)) continue
    byReceipt.set(b.id, b)
    boosts.push(b)
  }
  for (const ev of notes) {
    const by = String(ev?.pubkey ?? "").toLowerCase()
    if (ev?.kind !== 1 || !followSet.has(by) || !(ev.created_at >= since)) continue
    const ids = podcastIdsInTags(ev.tags)
    if (!ids.length || ids.some(x => isFakeGuid(x.id.guid))) continue
    if (judgeNote(ev, gate) !== VERDICTS.inside) continue
    const message = clean(ev.content)
    const paid = referencedIds(ev.content).map(id => byReceipt.get(id)).find(b => b?.booster === by)
    if (paid) { if (!paid.message) paid.message = message; continue }
    boosts.push({ id: ev.id, booster: by, sats: 0, at: ev.created_at, ids, message })
  }

  const rows = new Map()
  for (const b of [...boosts].sort((x, y) => y.at - x.at)) {
    const about = aboutOf(b.ids)
    if (!about) continue
    const key = podcastValue(about.main.id)
    const row = rows.get(key) ?? { key, podcastId: about.main.id, showId: null, hint: null, boosters: [], sats: 0, latest: 0, messages: [] }
    if (!row.showId && about.show && about.show !== about.main) row.showId = about.show.id
    if (!row.hint && about.main.hint) row.hint = about.main.hint
    if (!row.boosters.includes(b.booster)) row.boosters.push(b.booster)
    row.sats += b.sats
    row.latest = Math.max(row.latest, b.at)
    if (b.message && !row.messages.some(m => m.pubkey === b.booster && m.text === b.message)) row.messages.push({ pubkey: b.booster, text: b.message })
    rows.set(key, row)
  }
  return [...rows.values()].sort((a, b) => b.boosters.length - a.boosters.length || b.sats - a.sats || b.latest - a.latest)
}

/** "Boosted by Henrik", or "Boosted by Henrik + 2" with several. `nameOf(pubkey)` gives a display name or "". */
export function boostedLine(boosters, nameOf = () => "") {
  if (!boosters?.length) return ""
  const name = nameOf(boosters[0]) || "someone"
  return boosters.length > 1 ? `Boosted by ${name} + ${boosters.length - 1}` : `Boosted by ${name}`
}
