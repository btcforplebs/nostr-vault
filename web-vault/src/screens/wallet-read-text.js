import { WalletTimeout, isMinibits, walletName } from "../net/wallet.js"

/** What a read that got no answer says: Minibits sleeps while it is closed, so the fix is to open it and look again
 *  (fit doc M2). Anything else is said as it is. `touch`: a pull is how to look again there; elsewhere Try again. */
export function readTimeoutText(conn, e, touch = globalThis.matchMedia?.("(pointer: coarse)").matches) {
  if (!(e instanceof WalletTimeout)) return String(e?.message ?? e)
  const who = walletName(conn)
  return `${who} didn't answer. Open ${isMinibits(conn) ? "Minibits" : "your wallet"}, then ${touch ? "pull to refresh" : "try again"}.`
}

