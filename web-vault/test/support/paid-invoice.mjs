// A test-only bolt11 with a real payment hash, and the preimage that pays it: payInvoice checks
// sha256(preimage) == the invoice's payment hash (net/wallet.js preimageMatches). Same writer as wallet-zaps.test.mjs.
import { createHash } from "node:crypto"

const CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
function polymod(values) {
  const G = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]; let chk = 1
  for (const v of values) { const b = chk >>> 25; chk = ((chk & 0x1ffffff) << 5) ^ v; for (let i = 0; i < 5; i++) if ((b >>> i) & 1) chk ^= G[i] }
  return chk
}
const toWords = hex => { const out = []; let acc = 0, bits = 0; for (const byte of Buffer.from(hex, "hex")) { acc = (acc << 8) | byte; bits += 8; while (bits >= 5) { bits -= 5; out.push((acc >> bits) & 31) } } if (bits) out.push((acc << (5 - bits)) & 31); return out }

const num = (n, len) => Array.from({ length: len }, (_, i) => Math.floor(n / 32 ** (len - 1 - i)) % 32)

/** A bolt11 for `hrp` (amount in it) carrying payment hash `hashHex`, zero signature, valid checksum. `at`: made then
 *  (unix seconds), good for `lasts` seconds. */
export function invoiceWithHash(hashHex, hrp = "lnbc210n", { at, lasts } = {}) {
  const p = toWords(hashHex)
  const data = [...(at ? num(at, 7) : Array(7).fill(1)), 1, Math.floor(p.length / 32), p.length % 32, ...p, ...(lasts ? [6, 0, 6, ...num(lasts, 6)] : []), ...Array(104).fill(0)]
  const expand = [...[...hrp].map(c => c.charCodeAt(0) >> 5), 0, ...[...hrp].map(c => c.charCodeAt(0) & 31)]
  const mod = polymod([...expand, ...data, 0, 0, 0, 0, 0, 0]) ^ 1
  const check = Array.from({ length: 6 }, (_, i) => (mod >> (5 * (5 - i))) & 31)
  return hrp + "1" + [...data, ...check].map(w => CHARSET[w]).join("")
}

export const sha256Hex = hex => createHash("sha256").update(Buffer.from(hex, "hex")).digest("hex")

/** -> { preimage, invoice }: an invoice (default 21 sats) the preimage pays. */
export function paidInvoice(preimage = "ab".repeat(32), hrp = "lnbc210n") {
  return { preimage, invoice: invoiceWithHash(sha256Hex(preimage), hrp) }
}
