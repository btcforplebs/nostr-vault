import { useEffect, useRef } from "preact/hooks"
import { BOX } from "../box/mode.js"
import { canDecrypt } from "../session.js"
import { startExtraChecks } from "../net/dm-extra-loop.js"
import { useDmTrust } from "./useDmTrust.js"

/** Looks for messages on a few more relays when the app opens or comes back on screen (net/dm-extra-relays.js). Its own
 *  code loads with the first check. On a box, the box's engine does this. */
export function useExtraRelays(ctx) {
  const me = ctx.session?.pubkey
  const ready = !BOX && !!ctx.account?.loaded && canDecrypt(ctx.session) && !ctx.signer?.readOnly
  const trusted = useDmTrust(ctx)
  const live = useRef(null)
  live.current = { ctx, trusted }
  useEffect(() => {
    if (!me || !ready) return
    return startExtraChecks(async ({ signal }) => {
      const { checkExtraRelays } = await import("../net/dm-extra-relays.js")
      if (!signal.aborted) await checkExtraRelays(live.current.ctx, { signal, trusted: live.current.trusted })
    })
  }, [me, ready])
}
