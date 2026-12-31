// The Dashboard's zaps, both ways, over the last 24 hours (Logen's lightning pill). Zapped to you: public receipts your
// own zap service published. You zapped: this browser's log of paid zaps (zaps-sent.js), your public receipts, and the
// wallet's history, joined by payment hash so one zap counts once. Reading only: nothing here pays, signs or saves.
import { askRelay } from "./relay-ask.js"
import { oneAsk } from "./pool.js"
import { bolt11Sats, zapRequest } from "./notifications.js"
import { paymentHashOf } from "./wallet-zaps.js"
import { listTransactions } from "./wallet-history.js"

const HEX64 = /^[0-9a-f]{64}$/
const tagOf = (tags, name) => tags?.find(t => t.length >= 2 && t[0] === name && t[1])?.[1] ?? null
const hexTag = (tags, name) => { const v = tagOf(tags, name); return HEX64.test(v ?? "") ? v : null }
const newestFirst = (a, b) => b.at - a.at || (a.key < b.key ? -1 : 1)

export const sumSats = rows => (rows ? rows.reduce((n, r) => n + r.sats, 0) : null)

/** A receipt as a row: { key, at, sats, from, to, noteId, address, comment }. `key`: its payment hash, or its own id
 *  when the invoice has none that reads. `from` is null for an anonymous zap. */
function rowOf(ev) {
  const invoice = tagOf(ev.tags, "bolt11"), req = zapRequest(ev), anon = !!req?.tags.some(t => t[0] === "anon")
  return {
    key: paymentHashOf(invoice) ?? ev.id, at: ev.created_at, sats: bolt11Sats(invoice),
    from: req && !anon ? req.pubkey : null, to: hexTag(ev.tags, "p"),
    noteId: hexTag(req?.tags, "e"), address: tagOf(req?.tags, "a"), comment: String(req?.content ?? "").trim(),
  }
}
const receiptRows = (receipts, since) => receipts.filter(r => r?.kind === 9735 && Array.isArray(r.tags) && r.created_at >= since).map(rowOf).filter(r => r.sats > 0)
/** Rows with one per key: a later one only fills in what an earlier one doesn't say. */
function joined(rows) {
  const by = new Map()
  for (const r of rows) by.set(r.key, { ...r, ...by.get(r.key) })
  return [...by.values()].sort(newestFirst)
}

/** Zaps to `owner` since `since`, newest first, from receipts already checked (zaps.js trustedReceipts). */
export const receivedZaps = (receipts, { owner, since }) => joined(receiptRows(receipts.filter(r => r?.tags?.some?.(t => t[0] === "p" && t[1] === owner)), since))

/**
 * Zaps `owner` sent since `since`, newest first, or null when nothing could say: no relay or wallet answered and the
 * log is empty. `log`: readSentZaps; `receipts`, `wallet`: fetchReceipts' and walletSent's, null when they didn't answer.
 */
export function sentZaps({ log = [], receipts, wallet }, { owner, since }) {
  if (!receipts && !wallet && !log.some(e => e.at >= since)) return null
  const mine = (receipts ?? []).filter(r => zapRequest(r)?.pubkey === owner)
  return joined([...log.map(e => ({ key: e.hash, at: e.at, sats: e.sats })), ...receiptRows(mine, since), ...(wallet ?? [])]).filter(r => r.at >= since)
}

/**
 * The checked receipts `filter` finds, each relay asked on its own, or null when no relay answered: only an EOSE, or
 * events, is an answer (relay-ask.js). `trust`: zaps.js receiptTrust; one that fails leaves nothing checked, so null.
 */
export async function fetchReceipts(relays, filter, { trust, ask = askRelay }) {
  const shared = oneAsk(), found = new Map()
  let answered = false
  await Promise.all(relays.map(async url => {
    let evs
    try { evs = await ask(url, filter, { ask: shared }); answered = true } catch (e) { evs = e?.events ?? []; answered ||= evs.length > 0 }
    for (const ev of evs) if (ev?.kind === 9735) found.set(ev.id, ev)
  }))
  if (!answered) return null
  const all = [...found.values()]
  return all.length ? trust(all).then(ok => Object.assign(ok, { asked: all.length }), () => null) : all
}

/** The filter for receipts of zaps `owner` sent (NIP-57 `P`; not every zap service adds it). */
export const sentFilter = (owner, since) => ({ kinds: [9735], "#P": [owner], since, limit: 500 })

const PAGE = 50, PAGES = 4
/**
 * Zaps in the wallet's own history whose request `owner` signed, or null when the wallet doesn't share it or doesn't
 * answer. One wallet serves every account here, so an anonymous zap, which could be another account's, is left out.
 */
export async function walletSent(conn, { owner, since, list = listTransactions }) {
  const rows = []
  try {
    for (let i = 0; i < PAGES; i++) {
      const page = await list(conn, { limit: PAGE, offset: i * PAGE })
      for (const t of page) {
        const key = HEX64.test(t.id) ? t.id : paymentHashOf(t.id), at = t.settled_at ?? t.created_at
        if (!key || at < since || t.direction !== "outgoing" || t.state !== "settled" || t.zap?.sender !== owner || t.zap.anonymous) continue
        rows.push({ key, at, sats: t.sats, from: owner, to: t.zap.recipient, noteId: t.zap.noteId, address: null, comment: t.zap.comment ?? "" })
      }
      if (page.length < PAGE || page.at(-1).created_at < since) break
    }
  } catch { return rows.length ? rows : null }
  return rows
}

/** Where the bolt sits: the smaller side never under 37 px of the pill (32 and the rim), however small its share.
 *  -> { state: "empty" | "missing" | "in" | "out" | "both", bolt: a CSS length } */
export function pillPlace(toYou, youSent) {
  if (toYou == null || youSent == null) return { state: "missing", bolt: "50%" }
  if (!toYou && !youSent) return { state: "empty", bolt: "50%" }
  if (!youSent) return { state: "in", bolt: "calc(100% - 18px)" }
  if (!toYou) return { state: "out", bolt: "18px" }
  return { state: "both", bolt: `clamp(37px, calc(5px + (100% - 10px) * ${(toYou / (toYou + youSent)).toFixed(4)}), calc(100% - 37px))` }
}
