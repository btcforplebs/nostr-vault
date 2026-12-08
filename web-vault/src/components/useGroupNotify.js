import { useEffect, useRef, useState } from "preact/hooks"
import { getGroups, onGroups } from "../net/groups.js"
import { getBlocks } from "../net/blocks.js"
import { getProfile, fetchProfiles } from "../net/profiles.js"
import { notifyOn, onNotifyPref, permission } from "../net/notify-watch.js"
import { readTypes, onTypes } from "../net/notify-prefs.js"
import { showDmText } from "../net/dm-notify.js"
import { readGroupMark, writeGroupMark, groupNotices, groupOnScreen, groupSenders } from "../net/group-notify.js"
import { showNotice } from "../net/notify-show.js"
import { groupSeen } from "../net/group-seen.js"
import { groupFold } from "../net/group-web-fold.js"
import { useDmTrust } from "./useDmTrust.js"
import { groupMutes } from "../net/group-mute.js"

const nameOf = pk => getProfile(pk)?.name ?? ""
// The same switches as a DM's (useDmNotify): browser notifications on, allowed, and Direct Messages on.
const wanted = () => notifyOn() && permission() === "granted" && readTypes().dms

/**
 * Group chat notifications while the tab is open, beside useDmNotify: each new message in one of the account's groups
 * from someone not blocked, in a group not muted here (group-mute.js), raises a notification titled with the group's name; a click opens that group. The groups are
 * already read for the whole app (main.jsx startGroups), so this asks no relay and no signer.
 */
export function useGroupNotify(ctx) {
  const me = ctx.session?.pubkey
  const [on, setOn] = useState(wanted)
  useEffect(() => { const f = () => setOn(wanted()); const a = onNotifyPref(f), b = onTypes(f); return () => { a(); b() } }, [])
  const live = useRef(ctx)
  live.current = ctx
  // The trust set the chat folds on (GroupChatScreen), read at each check so a follow applies at once.
  const trust = useRef(null)
  trust.current = useDmTrust(ctx)
  useEffect(() => {
    if (!me || !on) return
    let mark = readGroupMark(me), busy = false, again = false
    const check = async () => {
      if (busy) { again = true; return }
      busy = true
      try {
        do {
          again = false
          const g = getGroups()
          if (g.me !== me) continue
          const blocksLoaded = getBlocks().pubkey === me
          const blocked = blocksLoaded ? getBlocks().blocked : new Set()
          // A message from outside your web says its fold label, as the chat folds it (nothing revealed here).
          const foldOf = m => groupFold(m, { me, follows: live.current.account?.follows ?? [], trusted: trust.current, blocked, blocksLoaded })
          const opts = { seen: groupSeen(me), blocked, mutes: groupMutes(me), onScreen: groupOnScreen(), foldOf }
          // Names for the text: only when something will be raised.
          const first = groupNotices(g, me, { ...opts, mark })
          const senders = first.notices.length ? groupSenders(g, me, mark) : []
          if (senders.length) await fetchProfiles(live.current.vault, senders, live.current.account?.relays?.read ?? []).catch(() => {})
          const out = groupNotices(getGroups(), me, { ...opts, mark, nameOf, showText: showDmText() })
          if (out.mark !== mark) { mark = out.mark; writeGroupMark(me, mark) }
          if (wanted()) for (const n of out.notices) await showNotice(n)
        } while (again)
      } finally { busy = false }
    }
    const off = onGroups(() => { check().catch(() => {}) })
    check().catch(() => {})
    return off
  }, [me, on])
}
