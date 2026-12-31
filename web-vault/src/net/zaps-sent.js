// The zaps this account sent from Nostr Vault in this browser, for the Dashboard's "sats you zapped"
// (net/dashboard-zaps.js): only when, how many sats and the invoice's payment hash. Written once the wallet says a zap
// is paid (net/zaps.js zap), never before. One localStorage key per account, "nv-zaps-sent:<pubkey>", so signing out,
// removing the account and Reset Everything delete it (haven/vault.js accountKeys). It never leaves this browser.
import { loadAccounts } from "../session.js"
import { paymentHashOf } from "./wallet-zaps.js"

const KEY = "nv-zaps-sent", HEX64 = /^[0-9a-f]{64}$/
export const KEEP_S = 48 * 3600
const seconds = () => Math.floor(Date.now() / 1000)
const good = e => Number.isFinite(e?.at) && Number.isInteger(e?.sats) && e.sats > 0 && HEX64.test(e?.hash ?? "")

/** `me`'s log -> [{ at, sats, hash }], nothing older than KEEP_S. */
export function readSentZaps(me, { storage = globalThis.localStorage, now = seconds() } = {}) {
  try {
    const v = JSON.parse(storage?.getItem(`${KEY}:${me}`) ?? "[]")
    return Array.isArray(v) ? v.filter(e => good(e) && e.at >= now - KEEP_S) : []
  } catch { return [] }
}

/** Writes down a paid zap, once per payment hash. An account signed out meanwhile gets nothing back. Never throws: the
 *  zap is already paid. */
export function logSentZap(me, sats, invoice, { storage = globalThis.localStorage, now = seconds() } = {}) {
  try {
    const hash = paymentHashOf(invoice)
    if (!hash || !loadAccounts(storage).some(a => a.pubkey === me)) return
    const log = readSentZaps(me, { storage, now })
    if (!log.some(e => e.hash === hash)) log.push({ at: now, sats, hash })
    storage.setItem(`${KEY}:${me}`, JSON.stringify(log))
  } catch {}
}
