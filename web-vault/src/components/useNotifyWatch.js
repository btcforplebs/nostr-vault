import { useEffect, useRef } from "preact/hooks"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { useTrustedWeb } from "./useDmTrust.js"
import { startNotifyWatch } from "../net/notify-loop.js"
import { useDmNotify } from "./useDmNotify.js"
import { useGroupNotify } from "./useGroupNotify.js"
import { useExtraRelays } from "./useExtraRelays.js"

/**
 * While the app is open for an account: asks the user's relays for new Vault activity every POLL_MS (a background tab
 * every HIDDEN_POLL_MS, and at once on coming back to it), keeps the count of lines newer than
 * the Vault list's seen mark in the tab's title, and raises a browser notification for each new line when the user
 * turned them on. Pull only, and only while a page is open.
 */
export function useNotifyWatch(ctx) {
  const me = ctx.session?.pubkey
  const relays = uniq([...(ctx.account?.relays?.read ?? []), ...DEFAULT_RELAYS])
  const live = useRef(ctx)
  live.current = ctx
  const network = useRef(new Set())
  network.current = useTrustedWeb(ctx) // the Vault list's network: notes from outside it don't count or pop up
  useEffect(() => {
    if (!me) return
    return startNotifyWatch({ me, relays, live, network })
  }, [me, relays.join(" ")])
}

/** useNotifyWatch as an element, for the signed-in part of the app. */
export function NotifyWatch({ ctx }) {
  useNotifyWatch(ctx)
  useDmNotify(ctx)
  useGroupNotify(ctx)
  useExtraRelays(ctx)
  return null
}
