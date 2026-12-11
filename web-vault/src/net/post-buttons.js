// Wallet & Zaps › "Zap buttons on posts" (plan W-W1, RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md §2): whether the
// app shows zap buttons. It used to sit in Settings › Appearance › Post buttons; it now lives on the Wallet screen.
// Kept in this browser under the iPhone's key and value: "⚡️" on, "" off, never set = on (showsZap also takes a bare ⚡).
// The bolt needs a wallet as well (canZap): with no wallet it is hidden everywhere, whatever this says.
const KEY = "postButtons"
/** Set once the first wallet has turned zap buttons on, so a later "off" is never undone by connecting again. */
export const AUTO_ON_KEY = "nv.zapButtonsAutoOnDone"

export const showsZap = value => String(value ?? "").includes("⚡")

const listeners = new Set()
/** Call `f(on)` whenever the switch changes. -> unsubscribe */
export function onZapButton(f) { listeners.add(f); return () => listeners.delete(f) }

export function zapButtonOn(storage = globalThis.localStorage) {
  try {
    const value = storage?.getItem?.(KEY)
    return value == null ? true : showsZap(value)
  } catch { return true }
}
export function setZapButton(on, storage = globalThis.localStorage) {
  try { storage?.setItem?.(KEY, on ? "⚡️" : "") } catch {}
  const now = zapButtonOn(storage)
  for (const f of [...listeners]) try { f(now) } catch {}
}

/**
 * The first wallet turns zap buttons on, once (plan §2b "Auto-on"). After that the switch is the user's: turning it
 * off stays off through any later connect. An "off" saved before this existed is the user's choice too and is kept.
 * -> true when this call turned them on.
 */
export function autoOnZapButtons(storage = globalThis.localStorage) {
  try {
    if (storage?.getItem?.(AUTO_ON_KEY)) return false
    storage?.setItem?.(AUTO_ON_KEY, "1")
    if (storage?.getItem?.(KEY) != null) return false // explicitly set before: leave it
  } catch { return false }
  setZapButton(true, storage)
  return true
}

/** One answer for every bolt (plan §2d): a wallet to pay from, the switch on, and a sign-in that can sign the zap
 *  request. `wallet` is net/wallet.js walletState(); its `payer` is the NWC link or the built-in wallet (W1). */
export const canZap = ({ wallet, readOnly = false, on = zapButtonOn() }) => (wallet?.payer !== undefined ? !!wallet.payer : wallet?.status === "ready") && !readOnly && !!on
