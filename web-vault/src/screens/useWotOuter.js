// The far rings for your own globe on the WoT tab (net/trust-map-outer.js): this browser's copy of a desktop Vault's
// rank for the account (net/rank-copy-store.js), less your blocks. No desktop Vault pairs with this browser (the
// browser mesh is gone), so while there is no copy the invite rings show. Re-read when a copy arrives. The web twin of Apple's TrustMapOuterWatch.
import { useEffect, useMemo, useState } from "preact/hooks"
import { rankCopyFor, onRankCopy } from "../net/rank-copy-store.js"
import { makeOuter } from "../net/trust-map-outer.js"

/** -> the outer rings for `me`, or the invite rings while nothing is known. `blocked`: a Set of hex keys. */
export function useWotOuter(me, blocked) {
  const [round, bump] = useState(0)
  useEffect(() => onRankCopy(account => { if (account === me) bump(n => n + 1) }), [me])
  return useMemo(() => makeOuter(rankCopyFor(me), false, blocked ?? new Set()), [me, blocked, round])
}
