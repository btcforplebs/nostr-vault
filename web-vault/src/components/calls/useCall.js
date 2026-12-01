// Calls: the screens' view of the call service (net/calls/call-service.js), and the hook that runs it for the
// signed-in account: it listens on the account's DM inbox relays (the ones Messages reads) while the app is open.
import { useEffect, useRef, useState } from "preact/hooks"
import { getCall, onCall, startCallService } from "../../net/calls/call-service.js"
import { onResyncNeeded } from "../../net/dms.js"
import { getBlocks } from "../../net/blocks.js"
import { inboxRelays } from "../../screens/MessagesScreen.jsx"

/** The call as the screens draw it; re-renders on every change. */
export function useCall() {
  const [s, set] = useState(getCall)
  useEffect(() => onCall(set), [])
  return s
}

/** Run the call service for this account (once, in the app shell). A read-only sign-in can't call. */
export function useCallService(ctx) {
  const live = useRef(ctx)
  live.current = ctx
  const me = ctx.session?.pubkey
  const readOnly = !!ctx.signer?.readOnly
  useEffect(() => {
    if (!me || readOnly) return
    let stop = () => {}, stopped = false
    const isBlocked = pk => { const b = getBlocks(); return b.pubkey === me && b.blocked.has(pk) }
    const start = async () => {
      const relays = await inboxRelays(live.current).catch(() => [])
      if (stopped) return
      stop()
      stop = startCallService(() => live.current, relays, { isBlocked })
    }
    start()
    // A relay was dropped or an inbox found late: listen again, unless a call is on (it would be cut).
    const off = onResyncNeeded(() => { const p = getCall().state.phase; if (p === "idle" || p === "ended") start() })
    return () => { stopped = true; off(); stop() }
  }, [me, readOnly])
}
