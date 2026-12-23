// What became of paying an invoice, from a message or pasted in Wallet > Send, while this page is open: its card keeps
// saying so after the pay sheet is closed or the message leaves the screen, and nothing pays it a second time meanwhile
// (components/MessageInvoice.jsx, screens/WalletSend.jsx).
import { WalletError, WalletTimeout } from "./wallet.js"
import { payBolt11 } from "./wallet-send.js"

// The wallet's answers that prove nothing was paid (iPhone and Mac: NWCReply.refusedCodes).
const REFUSED = new Set(["PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED", "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED", "UNSUPPORTED_ENCRYPTION"])
/** Whether a payment that ended in `e` may have gone through: no answer in time, or an answer that doesn't rule it out.
 *  Any other error is from before the request went out. */
export const mayBePaid = e => e instanceof WalletTimeout || (e instanceof WalletError && !REFUSED.has(String(e.code).toUpperCase()))

const states = new Map() // invoice -> "paying" | "paid" | "unsure" (the wallet didn't say; it may still go through)
const listeners = new Set()
export const paidState = invoice => states.get(invoice) ?? ""
export const onPaidState = f => { listeners.add(f); return () => listeners.delete(f) }
const set = (invoice, s) => { if (s) states.set(invoice, s); else states.delete(invoice); for (const f of listeners) f() }

/** Pays with `pay()` unless this invoice is already being paid, was paid, or may have been. A payment that failed for
 *  certain can be tried again. */
export async function payOnce(invoice, pay) {
  const had = paidState(invoice)
  if (had) throw new Error(had === "paid" ? "This invoice is already paid." : had === "paying" ? "This invoice is already being paid." : "This invoice may already be paid. Check History first.")
  set(invoice, "paying")
  try { const r = await pay(); set(invoice, "paid"); return r } catch (e) { set(invoice, mayBePaid(e) ? "unsure" : ""); throw e }
}

/** payBolt11, once per invoice. */
export const payInvoiceOnce = (conn, invoice, opts) => payOnce(invoice, () => payBolt11(conn, invoice, opts))
