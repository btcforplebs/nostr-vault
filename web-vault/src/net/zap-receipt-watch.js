// After a zap the wallet didn't answer in time, look for its receipt (kind 9735): the iPhone's ZapReceiptWatcher and
// ZapPendingGuard (Models/ZapPending.swift), for the web (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md M3, M4). A wallet
// woken by a push, such as Minibits, can pay well after the reply wait, and the receipt is the proof every zap service
// gives. While a zap waits, a second zap to the same thing asks first; when the window closes with no receipt, the zap
// is called what it is: the wallet never got it.
import { pool } from "./pool.js"

/** How long to look for the receipt, from when the invoice went to the wallet (ZapWait.receipt), and between looks. */
export const RECEIPT_WINDOW_MS = 600_000
export const RECEIPT_POLL_MS = 6_000

const tagOf = (tags, name) => tags?.find(t => t[0] === name)?.[1]

/** Whether `ev` is the receipt for our zap (ZapReceiptMatch.matches): from the recipient's zap service when it named
 *  one, and quoting our invoice or our zap request. */
export function receiptMatches(ev, { requestId, invoice, publisher }) {
  if (ev?.kind !== 9735) return false
  if (publisher && ev.pubkey?.toLowerCase() !== publisher.toLowerCase()) return false
  const bolt11 = tagOf(ev.tags, "bolt11")
  if (bolt11 && invoice && bolt11.toLowerCase() === invoice.toLowerCase()) return true
  try {
    const id = JSON.parse(tagOf(ev.tags, "description") ?? "")?.id
    return !!requestId && typeof id === "string" && id.toLowerCase() === requestId.toLowerCase()
  } catch { return false }
}

/** The filter the receipt is looked for with: the recipient, the note when there is one, from just before the zap. */
export const receiptFilter = ({ request, recipient, noteId }) => ({
  kinds: [9735], "#p": [recipient], since: request.created_at - 10, limit: 50, ...(noteId ? { "#e": [noteId] } : {}),
})

/**
 * Look for the receipt of `zap` = { request (the signed 9734), invoice, recipient, noteId?, publisher?, relays } until
 * `windowMs` has passed. -> true once it is seen, false when the window closed without it. `query`, `sleep`, `now`:
 * fakes in tests.
 */
export async function waitForReceipt(zap, { windowMs = RECEIPT_WINDOW_MS, pollMs = RECEIPT_POLL_MS, now = Date.now,
  sleep = ms => new Promise(r => setTimeout(r, ms)), query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const deadline = now() + windowMs, filter = receiptFilter(zap)
  const want = { requestId: zap.request.id, invoice: zap.invoice, publisher: zap.publisher }
  while (now() < deadline) {
    const events = await query(zap.relays, filter, { maxWait: pollMs }).catch(() => [])
    if (events.some(ev => receiptMatches(ev, want))) return true
    if (now() >= deadline) break
    await sleep(pollMs)
  }
  return false
}

// Zaps waiting on a receipt, by what they zap (ZapPendingGuard): so a second tap asks before paying again.
const pending = new Map() // key -> when it started
/** One key per zapped thing: the note, else the stream or article address, else the person. */
export const pendingKey = ({ noteId, address, recipient }) => noteId ? `e:${noteId}` : address ? `a:${address}` : `p:${recipient}`
export const isZapPending = (key, at = Date.now()) => pending.has(key) && at - pending.get(key) < RECEIPT_WINDOW_MS
export const beginPending = (key, at = Date.now()) => { pending.set(key, at) }
export const endPending = key => { pending.delete(key) }
