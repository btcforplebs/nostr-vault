// Lightning invoices and Cashu tokens written in a message: what counts as one and what an invoice says (Apple
// Bolt11.details, NoteInvoices). Only reads the text: no wallet, no mint, no network.
import { invoiceAmountless, invoiceMsat } from "./bolt11.js"

// An invoice, with or without "lightning:": network, amount, "1", then enough data for a time and a signature.
export const INVOICE = String.raw`(?<![0-9A-Za-z])(?:lightning:(?:\/\/)?)?ln(?:bcrt|bc|tbs|tb)[0-9]{0,19}[munp]?1[02-9ac-hj-np-z]{117,}(?![0-9A-Za-z])`
// A token, with or without "cashu:". The pattern is read without case, so cashuToken checks the "cashuA" / "cashuB".
export const CASHU = String.raw`(?<![0-9A-Za-z_/=-])(?:cashu:(?:\/\/)?)?cashu[AB][A-Za-z0-9_-]{40,}={0,2}(?![0-9A-Za-z_-])`

/** The longest invoice that gets a card: several times any real one. */
const MAX_INVOICE = 5000
const B32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
const AN_HOUR = 3600 // BOLT-11: how long an invoice that names no expiry lasts

/** 5-bit words as text (a description field), the padding at the end dropped. */
function textOf(words) {
  const out = []
  let acc = 0, bits = 0
  for (const w of words) {
    acc = (acc << 5) | w; bits += 5
    if (bits >= 8) { bits -= 8; out.push((acc >> bits) & 255); acc &= (1 << bits) - 1 }
  }
  return new TextDecoder().decode(new Uint8Array(out)).trim()
}
const numberOf = words => words.reduce((n, w) => n * 32 + w, 0)

/** What an invoice says -> { amount: { sats } | { unspecified }, memo, expires (unix seconds), test (it is for a test
 *  network, whose sats are worth nothing) }, or null when it can't
 *  be read. Its signature isn't checked: the wallet checks the invoice it is asked to pay. */
export function invoiceDetails(invoice) {
  const s = String(invoice ?? "").toLowerCase()
  if (s.length > MAX_INVOICE) return null
  const msat = invoiceMsat(s)
  if (msat == null && !invoiceAmountless(s)) return null
  const amount = msat == null ? { unspecified: true } : { sats: Math.floor(msat / 1000) }
  const words = [...s.slice(s.lastIndexOf("1") + 1)].map(c => B32.indexOf(c)), end = words.length - 110 // signature and checksum
  if (end <= 7 || words.includes(-1)) return null
  let memo = "", lasts = AN_HOUR
  for (let i = 7; i + 3 <= end;) {
    const from = i + 3, to = from + words[i + 1] * 32 + words[i + 2], type = B32[words[i]]
    if (to > end) return null
    if (type === "d") memo = textOf(words.slice(from, to))
    else if (type === "x" && to - from <= 10) lasts = numberOf(words.slice(from, to))
    i = to
  }
  return { amount, memo, expires: numberOf(words.slice(0, 7)) + lasts, test: /^ln(?:tb|bcrt)/.test(s) }
}

/** The invoice in a link of a message, small letters and no "lightning:", or null when it isn't one that reads. */
export function invoiceOf(token) {
  const s = /^(?:lightning:(?:\/\/)?)?(ln(?:bc|tb)[0-9a-z]+)$/i.exec(token)?.[1].toLowerCase()
  const details = s ? invoiceDetails(s) : null
  return details && { invoice: s, details }
}

/** The Cashu token in a link of a message, without "cashu:", or null. */
export const cashuToken = token => /^(?:cashu:(?:\/\/)?)?(cashu[AB][A-Za-z0-9_-]+={0,2})$/.exec(token)?.[1] ?? null

/** "1,000 sats" | "Any amount". */
export const amountText = a => (a.unspecified ? "Any amount" : !a.sats ? "Less than 1 sat" : a.sats === 1 ? "1 sat" : `${a.sats.toLocaleString("en-US")} sats`)

/** "Expired" | "Expires in 12 min", in one unit. */
export function expiryText(expires, now) {
  const left = expires - now
  if (left <= 0) return "Expired"
  if (left < 60) return "Expires in under a minute"
  const [n, unit] = left < 3600 ? [left / 60, "min"] : left < 86400 ? [left / 3600, "h"] : [left / 86400, "d"]
  return `Expires in ${Math.floor(n)} ${unit}`
}
