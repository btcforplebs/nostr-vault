// What became of paying an invoice, from a message or pasted in Wallet > Send: its card keeps saying so after the pay
// sheet is closed, the message leaves the screen or the page is reloaded, and nothing pays it a second time meanwhile
// (components/MessageInvoice.jsx, screens/WalletSend.jsx). An invoice is known by its payment hash. Written down here in
// localStorage before the wallet is asked, one key per invoice and account: "nv-invoice-paid:<hash>:<pubkey>" ->
// { state, at, expires }, never the invoice, its note or the chat. Signing out deletes them (haven/vault.js accountKeys).
import { mayBePaid } from "./wallet.js"
import { payBolt11 } from "./wallet-send.js"
import { paymentHashOf } from "./wallet-zaps.js"
import { invoiceDetails } from "./message-money.js"
import { accountKey } from "./account-key.js"

const KEY = "nv-invoice-paid:", KEEP_S = 30 * 86400 // kept this long after the invoice expires
const seconds = () => Math.floor(Date.now() / 1000)
/** What an invoice is known by: its payment hash, or its text when it has none (no wallet pays that: not saved). */
const hashOf = invoice => paymentHashOf(invoice)
const idOf = invoice => hashOf(invoice) ?? String(invoice ?? "").trim().toLowerCase()

const here = new Map() // id -> "paying" | "paid" | "unsure" (the wallet didn't say; it may still go through), by this page
const listeners = new Set()
export const onPaidState = f => { listeners.add(f); return () => listeners.delete(f) }
const changed = () => { for (const f of listeners) f() }
// Another tab paid one, or signed out.
globalThis.addEventListener?.("storage", e => { if (!e.key || e.key.startsWith(KEY)) changed() })

const keysOf = prefix => { const out = []; for (let i = 0; i < localStorage.length; i++) { const k = localStorage.key(i); if (k?.startsWith(prefix)) out.push(k) } return out }
const readAt = key => { try { return JSON.parse(localStorage.getItem(key)) } catch { return null } }
/** What an earlier page, another tab or another account here wrote down. One left "paying" may have been paid, and so
 *  may one that doesn't read. */
function saved(hash) {
  try {
    const all = keysOf(KEY + hash)
    return !all.length ? "" : all.some(k => readAt(k)?.state === "paid") ? "paid" : "unsure"
  } catch { return "" }
}
/** -> whether it was written down. Drops the ones whose invoice expired long ago. */
function save(key, invoice, state) {
  try {
    const at = seconds()
    for (const k of keysOf(KEY)) { const v = readAt(k); if (v && Math.max(v.at, v.expires) + KEEP_S < at) localStorage.removeItem(k) }
    localStorage.setItem(key, JSON.stringify({ state, at, expires: invoiceDetails(invoice)?.expires ?? at }))
    return true
  } catch { return false }
}

/** How it ended. Gone meanwhile: signed out, so it isn't put back. Can't be written: it stays "paying", so unsure. */
function settle(key, invoice, end) {
  try { if (localStorage.getItem(key) == null) return; if (end) save(key, invoice, end); else localStorage.removeItem(key) } catch {}
}

const stateOf = (id, hash) => here.get(id) ?? (hash ? saved(hash) : "")
export const paidState = invoice => stateOf(idOf(invoice), hashOf(invoice))
const set = (id, s) => { if (s) here.set(id, s); else here.delete(id); changed() }

const REFUSAL = { paid: "This invoice is already paid.", paying: "This invoice is already being paid.",
  unsure: "This invoice may already be paid. Check History first. If it isn't there, ask for a new invoice." }
const refuse = had => { if (had) throw new Error(REFUSAL[had]) }
const askUnsaved = () => globalThis.confirm?.("This browser can't save that this invoice was paid, so after a reload Pay would show again. Pay anyway?") ?? false

/** Runs `work` while no other tab is paying this invoice. Where the browser has no locks (plain http), what is written
 *  down has to do. */
function alone(hash, work) {
  const locks = globalThis.navigator?.locks
  if (!hash || !locks) return work()
  return locks.request(KEY + hash, { ifAvailable: true }, lock => { if (!lock) refuse("paying"); return work() })
}

/** Pays with `pay()` unless this invoice is already being paid, was paid, or may have been. A payment that failed for
 *  certain can be tried again. */
export async function payOnce(invoice, pay) {
  const id = idOf(invoice), hash = hashOf(invoice)
  refuse(stateOf(id, hash))
  set(id, "paying")
  let end = ""
  try {
    return await alone(hash, async () => {
      if (hash) refuse(saved(hash)) // another tab, since
      const key = hash && accountKey(KEY + hash), kept = !!key && save(key, invoice, "paying")
      if (hash && !kept && !askUnsaved()) throw new Error("Not sent: this browser can't save that it was paid.")
      try { const r = await pay(); end = "paid"; return r } catch (e) { end = mayBePaid(e) ? "unsure" : ""; throw e } finally {
        if (kept) settle(key, invoice, end)
      }
    })
  } finally { set(id, end) }
}

/** payBolt11, once per invoice. */
export const payInvoiceOnce = (conn, invoice, opts) => payOnce(invoice, () => payBolt11(conn, invoice, opts))
