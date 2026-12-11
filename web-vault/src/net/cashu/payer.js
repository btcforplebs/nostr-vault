// The one payer seam on the web (W1; design §2 "NWC stays", §6). Twin of the iPhone's ZapPayer.swift +
// CashuWalletService.payInvoice and Android's ZapPayer.kt: every bolt11 a zap pays goes through payZap, which pays from
// the wallet walletState().payer names. A chosen built-in wallet that can't pay fails closed: it never falls back to
// the NWC link, so nothing is paid from a wallet the user didn't pick.
import { CashuError } from "./engine.js"
import { payerNow } from "../wallet.js"

/** The built-in wallet's refusals, in the iPhone's words (CashuBridge.swift CashuError.errorDescription). */
export function cashuLine(e) {
  switch (e?.code) {
    case "pending": return "Sent from your built-in wallet. The mint hasn't confirmed yet, so it may still pay."
    case "not_enough": return "Your built-in wallet doesn't have enough sats for this and the mint's fee."
    case "busy": return "Your built-in wallet is finishing an earlier payment. Try again in a moment."
    case "no_change": return "This mint can't give change, so paying from it would lose sats. Nothing was sent."
    case "unknown_mint": return "That mint isn't in your built-in wallet."
    case "no_wallet": return "There's no built-in wallet for this account on this device yet."
    case "fee_too_high": return "The mint's fee is too big for this amount. Nothing was sent."
    default: return `Your built-in wallet couldn't pay: ${e?.message ?? e}`
  }
}

/** A payment that went out and may still be paid: wait for the receipt, don't call it failed, don't pay again. */
export const mayStillSettle = e => e?.code === "pending"

/** Refusals that come before the engine journals the spend, so no money moved and the next mint may be tried. */
export const triesNextMint = code => ["not_enough", "no_change", "unknown_mint"].includes(code)

/** Mints with sats to spend, biggest first (ties by URL, so the order is fixed). */
export function payOrder(balance) {
  return Object.entries(balance?.per_mint ?? {}).filter(([, n]) => n > 0)
    .sort(([a, x], [b, y]) => (y - x) || (a < b ? -1 : a > b ? 1 : 0)).map(([mint, sats]) => ({ mint, sats }))
}

const fail = (code, message) => new CashuError(message, code)
const asCashu = e => e instanceof CashuError || e?.code ? e : fail("error", String(e?.message ?? e))

/**
 * Pay `bolt11` from the built-in wallet by melting at one mint (NUT-05): the biggest balance first, the next only when
 * one refused before any money moved. `pending` stops at once: paying the same invoice at a second mint could pay it
 * twice. An earlier unsettled payment blocks new ones until recover clears it: it may be this same invoice.
 * `maxFeeShare` refuses a mint whose fee reserve is over that share of the amount. -> { preimage, spent, change }
 */
export async function payFromCashu(engine, bolt11, { maxFeeShare } = {}) {
  const pending = (await engine.call("pending")) ?? []
  if (pending.length) {
    await engine.call("recover").catch(() => {})
    const still = ((await engine.call("pending")) ?? []).filter(op => !op?.stuck)
    if (still.length) throw fail("busy", "an earlier payment is still unsettled")
  }
  const order = payOrder(await engine.call("balance"))
  if (!order.length) throw fail("not_enough", "not enough")
  let first = null
  for (const { mint, sats } of order) {
    let quote
    try { quote = await engine.call("quote_melt", { mint, bolt11 }) } catch (e) { first ??= asCashu(e); continue }
    if (quote.amount + quote.fee_reserve > sats) { first ??= fail("not_enough", "not enough"); continue }
    if (maxFeeShare != null && quote.fee_reserve > quote.amount * maxFeeShare) { first ??= fail("fee_too_high", "fee too high"); continue }
    try { return await engine.call("melt", { melt: quote }) } catch (e) {
      const err = asCashu(e)
      if (!triesNextMint(err.code)) throw err
      first ??= err
    }
  }
  throw first ?? fail("not_enough", "not enough")
}

/**
 * Pay a zap's invoice from the wallet `wallet.payer` names. -> the preimage ("" when a mint gives none).
 * `nwc(conn, pr)`: net/wallet.js payInvoice. `cashu()`: the account's engine. `changed()`: after any built-in payment
 * that reached a mint (paid, refused after the call, or pending), so the Vault copy is brought up to date.
 * A built-in refusal throws an Error in the iPhone's words, with `.code` and `.mayStillSettle` kept.
 */
export async function payZap(wallet, pr, { nwc, cashu, changed = () => {} }) {
  const payer = payerNow(wallet)
  if (payer === "nwc") return nwc(wallet.conn, pr)
  if (payer !== "cashu") throw new Error("Connect a wallet first.")
  let engine
  try { engine = await cashu() } catch (e) {
    if (e?.code === "other_tab" || e?.code === "no_locks") throw e
    throw Object.assign(new Error(cashuLine({ code: "no_wallet" })), { code: "no_wallet" }) }
  try {
    const r = await payFromCashu(engine, pr)
    return typeof r?.preimage === "string" ? r.preimage : ""
  } catch (e) {
    throw Object.assign(new Error(cashuLine(e)), { code: e?.code, mayStillSettle: mayStillSettle(e) })
  } finally {
    Promise.resolve().then(changed).catch(() => {})
  }
}
