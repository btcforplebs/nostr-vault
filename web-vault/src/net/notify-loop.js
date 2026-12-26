// The notify watch's loop (useNotifyWatch), outside the hook so it can be driven without a page.
import { receiptTrust } from "./zaps.js"
import { fetchInbound, fetchFollowerLists, readInbound, readOwn, readLists, keepLists, mergeLists, clampSince, myNoteIds } from "./vault-lists.js"
import { readSeen, onSeen } from "./vault-new.js"
import { getProfile, fetchProfiles } from "./profiles.js"
import { getBlocks } from "./blocks.js"
import {
  pollDelay, pollOnReturn, notifyOn, permission, readMark, writeMark, readSince, unreadFrom, vaultLines, unreadLines, titleWith, noticesFor, lookingAtVault,
  setVaultUnread,
} from "./notify-watch.js"
import { readTypes, lineWanted } from "./notify-prefs.js"
import { showNotice, listenNoticeClicks } from "./notify-show.js"
import { uniq } from "./pool.js"
import { tellWindow } from "./notify-window.js"
import { watchMentions, roundWork, roundDone } from "./notify-live.js"

const nameOf = pk => getProfile(pk)?.name ?? ""

/** Starts the watch for `me` on `relays`. `live.current` is the app's ctx (vault, account), `network.current` the
 *  Vault list's network. -> stop() */
export function startNotifyWatch({ me, relays, live, network }) {
  const base = document.title.replace(/^\(\d+\+?\) /, "")
  let stopped = false, timer = null, lines = [], polling = false, lastPoll = 0
  let mark = readMark(me)
  const since = readSince(me)
  const from = () => unreadFrom(readSeen(me)?.activity ?? 0, since)
  const show = () => { const n = unreadLines(lines, from()).length; setVaultUnread(n); document.title = titleWith(n, base) }
  const rebuild = async () => {
    const { vault } = live.current
    const [inbound, own] = await Promise.all([readInbound(vault, me).catch(() => []), readOwn(vault, me).catch(() => [])])
    lines = vaultLines({ inbound, own, lists: readLists(me), me, blocked: getBlocks().pubkey === me ? getBlocks().blocked : new Set(), trusted: network.current })
    show()
  }
  const raise = async () => {
    const seenAt = from()
    const fresh = lines.filter(r => r.created_at > mark && r.created_at > seenAt)
    if (!fresh.length) return
    // Names for the text, the faces' profiles the list will draw anyway.
    await fetchProfiles(live.current.vault, uniq(fresh.flatMap(r => r.actors.slice(0, 2))), relays).catch(() => {})
    const types = readTypes()
    const out = noticesFor(lines, { mark, seenAt, nameOf, wanted: kind => lineWanted(kind, types) })
    mark = out.mark
    writeMark(me, mark)
    if (!notifyOn() || permission() !== "granted" || lookingAtVault()) return
    for (const n of out.notices) await showNotice(n)
  }
  const poll = async () => {
    if (stopped || polling) return
    polling = true
    lastPoll = Date.now()
    const { vault } = live.current
    const after = clampSince(Math.max(0, mark - 60))
    if (navigator.onLine !== false) {
      await Promise.allSettled([
        fetchInbound(vault, me, relays, { since: after, limit: 100, trust: receiptTrust(live.current) }),
        fetchFollowerLists(me, relays, { since: after, limit: 100, on: fresh => keepLists(me, mergeLists(readLists(me), fresh, me)) }),
        ...roundWork(), // the Vault list's own asks while it is open: one poll, not two (V-W3)
      ])
    }
    if (stopped) return
    await rebuild().catch(() => {})
    await raise().catch(() => {})
    roundDone({ live: false })
    polling = false
    if (!stopped) timer = setTimeout(poll, pollDelay(document.visibilityState === "hidden", mentions.up()))
  }
  const back = () => {
    if (document.visibilityState !== "visible" || !pollOnReturn({ polling, lastPoll })) return
    clearTimeout(timer)
    poll()
  }
  document.addEventListener("visibilitychange", back)
  // What tags the user as it is published (RT-1): filed, counted and raised at once; a reopen polls what was missed.
  const mentions = watchMentions({ vault: live.current.vault, me, relays, trust: evs => receiptTrust(live.current)(evs),
    quoteIds: () => myNoteIds(live.current.vault, me),
    onArrive: async () => { if (stopped) return; await rebuild().catch(() => {}); await raise().catch(() => {}); roundDone({ live: true }) },
    onReopen: () => { if (!stopped && !polling) { clearTimeout(timer); poll() } } })
  rebuild().catch(() => {}).then(poll)
  // A look at the Vault list moves its seen mark: the title's count follows at once.
  const offSeen = onSeen(show)
  const offClicks = listenNoticeClicks()
  const offWindow = tellWindow()
  addEventListener("hashchange", show)
  return () => { stopped = true; clearTimeout(timer); mentions.close(); document.removeEventListener("visibilitychange", back); offSeen(); offClicks(); offWindow(); setVaultUnread(0); removeEventListener("hashchange", show); document.title = base }
}
