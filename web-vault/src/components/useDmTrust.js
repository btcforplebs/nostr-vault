import { useEffect, useRef, useState } from "preact/hooks"
import { followLists } from "../net/wot.js"
import { trustedWeb } from "../net/notifications.js"
import { requestPeers, dmTrusted } from "../net/dm-trust.js"
import { followDistance, onTrustSettings } from "../net/trust-settings.js"
import { rankCopyFor, onRankCopy } from "../net/rank-copy-store.js"
import { dmHiddenPeers } from "../net/dm-muted.js"

// The trust set Messages splits on (net/dm-trust.js): Notifications' (trustedWeb over the follows' contact lists,
// wot.js followLists, whose cache the Web of Trust tab, Popular and Notifications share, so no list is fetched twice).
// Your follows alone until the lists come back, which keeps strangers out of the inbox and the Vault meanwhile (fails
// closed). The last set is kept here so the badge and the screens agree as soon as one of them has it.
let latest = { me: null, key: "", trusted: new Set() }
let waiting = { key: "", trusted: new Set() } // the follows alone, one Set per key, while the lists load
const listeners = new Set()

/** Your web two hops out (follows + the people they follow), as Notifications, the Vault list and the dashboard read
 *  it. Messages widens or narrows it by Follow Distance (useDmTrust). */
export function useTrustedWeb(ctx) {
  const me = ctx.session?.pubkey ?? null
  const follows = ctx.account?.follows ?? []
  const key = `${me}:${follows.length}:${follows[0] ?? ""}:${follows[follows.length - 1] ?? ""}`
  const [, setTick] = useState(0)
  useEffect(() => {
    const bump = () => setTick(t => t + 1)
    listeners.add(bump)
    return () => listeners.delete(bump)
  }, [])
  useEffect(() => {
    if (!me || (latest.me === me && latest.key === key && latest.trusted.size)) return
    followLists(me, follows).then(lists => {
      latest = { me, key, trusted: trustedWeb(follows, lists) }
      for (const cb of listeners) cb()
    }).catch(() => {})
  }, [key])
  if (latest.me === me && latest.key === key) return latest.trusted
  if (waiting.key !== key) waiting = { key, trusted: new Set(follows) }
  return waiting.trusted
}

/** Who Messages trusts: your web out to Settings › Who Can Reach You › Follow Distance (1 to 5 hops, dm-trust.js
 *  dmTrusted). Everyone else lands in Requests. */
export function useDmTrust(ctx) {
  const web = useTrustedWeb(ctx)
  const me = ctx.session?.pubkey ?? null
  const [, setTick] = useState(0)
  useEffect(() => {
    const bump = () => setTick(t => t + 1)
    const offA = onTrustSettings(bump), offB = onRankCopy(bump)
    return () => { offA(); offB() }
  }, [])
  const hops = followDistance(), copy = rankCopyFor(me), follows = ctx.account?.follows ?? []
  const memo = useRef({ key: null, set: null })
  if (memo.current.web !== web || memo.current.hops !== hops || memo.current.copy !== copy) memo.current = { web, hops, copy, set: dmTrusted({ follows, web, hops, copy }) }
  return memo.current.set
}

/** Who to leave out of unread counts: blocked people, people who wrote a muted word (dm-muted.js) and Requests (a
 *  request never raises a badge). */
export const hiddenFromUnread = (messages, me, blocked, trusted) => new Set([...dmHiddenPeers(messages, blocked), ...requestPeers(messages, me, trusted)])
