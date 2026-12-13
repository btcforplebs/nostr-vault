import { WalletError, WalletTimeout, appName, walletApp, walletName } from "../net/wallet.js"

/** What a read that got no answer says: the wallet app is closed or asleep, so the fix is to open it and look again
 *  (fit doc M2; Zeus fit doc §3 M2). Anything else is said as it is. `touch`: a pull is how to look again there;
 *  elsewhere Try again. */
export function readTimeoutText(conn, e, touch = globalThis.matchMedia?.("(pointer: coarse)").matches) {
  if (!(e instanceof WalletTimeout)) return String(e?.message ?? e)
  return `${walletName(conn)} didn't answer. Open ${appName(conn) ?? "your wallet"}, then ${touch ? "pull to refresh" : "try again"}.`
}

/** Zeus fit doc Z1: a Zeus connection expires (a week by default) and then answers RESTRICTED; a deleted one answers
 *  UNAUTHORIZED. Read as "this link can't do that", a Zeus link would just lose its balance and zaps quietly. */
export const ZEUS_EXPIRED_TEXT = "Your Zeus connection expired or was deleted. Make a new one in Zeus and paste it."
export const zeusExpired = (conn, e) => walletApp(conn) === "zeus" && e instanceof WalletError && (e.code === "RESTRICTED" || e.code === "UNAUTHORIZED")

/** What a failed wallet request says: an expired Zeus link, a read with no answer, or the error as it is. */
export function walletErrorText(conn, e, touch) {
  return zeusExpired(conn, e) ? ZEUS_EXPIRED_TEXT : readTimeoutText(conn, e, touch)
}
