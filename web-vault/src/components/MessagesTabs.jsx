// Messages' two lists (Logen 12-03), picked from the top-left pill as the Feed's feeds are: DM (one-to-one and multi-person rooms) and Groups (relay groups). Which tab
// shows is remembered across visits, and a tab with something unread wears a dot. Groups have no read marker on any
// relay, so this browser keeps one: the newest message time seen in each group, per account. A group seen for the
// first time once it has loaded counts as read up to then, so nothing old lights up the dot.
import { useEffect, useRef, useState } from "preact/hooks"
import { Icon, useDismiss } from "./FeedPickerMenu.jsx"
import { getGroups, onGroups } from "../net/groups.js"
import { ALL_GROUPS_ROW, menuGroups, messagesMenuRows } from "./messages-menu.js"
if (import.meta.env) import("../styles/messages-menu.css")

export const MESSAGES_TABS = [{ id: "direct", label: "DM" }, { id: "groups", label: "Groups" }]
const TAB_KEY = "nv-messages-tab"

/** The saved tab, or DM for anything else (nothing saved, an old value, no storage). */
export function savedMessagesTab(storage = globalThis.localStorage) {
  let raw = null
  try { raw = storage?.getItem(TAB_KEY) } catch {}
  return MESSAGES_TABS.some(t => t.id === raw) ? raw : "direct"
}

export function saveMessagesTab(tab, storage = globalThis.localStorage) {
  try { storage?.setItem(TAB_KEY, tab) } catch {}
}

const tabListeners = new Set()
/** Shows `t` on every Messages surface on the page and remembers it (the dock's hold menu picks DM with it too). */
export function setMessagesTab(t) {
  if (!MESSAGES_TABS.some(x => x.id === t)) return
  saveMessagesTab(t)
  for (const f of tabListeners) f(t)
}
/** The tab shown, the same on every Messages surface on the page; picking one remembers it. */
export function useMessagesTab() {
  const [tab, set] = useState(savedMessagesTab)
  useEffect(() => { const f = t => set(t); tabListeners.add(f); return () => tabListeners.delete(f) }, [])
  return [tab, setMessagesTab]
}

export { onGroupSeen, markGroupSeen, unreadGroups } from "../net/group-seen.js"
import { onGroupSeen, unreadGroups } from "../net/group-seen.js"
import { groupMutes, loudGroups, onGroupMute } from "../net/group-mute.js"

/** unreadGroups, redrawn when a chat is looked at or a group's mute changes. Every unread group, muted ones too: the
 *  Groups list's own rows (a muted one's dot goes grey there). */
export function useUnreadGroups(g) {
  const [, tick] = useState(0)
  useEffect(() => { const f = () => tick(n => n + 1); const a = onGroupSeen(f), b = onGroupMute(f); return () => { a(); b() } }, [])
  return unreadGroups(g)
}

/** The unread groups that light the Groups tab's dot: useUnreadGroups without the ones muted here (group-mute.js). */
export const useLoudUnreadGroups = g => loudGroups(useUnreadGroups(g), groupMutes(g?.me))

// Direct's speech bubble and Groups' people (the Feed picker's replies and following icons).
export const TAB_ICON = {
  direct: "M21 11.5a8.4 8.4 0 0 1-9 8.4 8.6 8.6 0 0 1-3.8-.9L3 21l1.9-5.2A8.4 8.4 0 0 1 12 3.5a8.4 8.4 0 0 1 9 8z",
  groups: "M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM2 21v-1a6 6 0 0 1 12 0v1M16 3.1a4 4 0 0 1 0 7.8M22 21v-1a6 6 0 0 0-4-5.6",
}

/** The top-left pill (Logen 12-03, the Feed picker's look: feed-mode-* in feeds.css), now a menu of DM, each joined
 *  group by name and All groups (Logen 079b2e26 + 82a62fad; Apple #3012), built in messages-menu.js. A red dot marks a
 *  row with something unread; the pill wears one while something not shown has some, so it isn't missed. Picking DM or
 *  All groups shows that list; picking a group opens its chat (beside Messages on a wide window). */
export function MessagesTabs({ tab, onPick, unread = {} }) {
  const [open, setOpen] = useState(false)
  const ref = useRef(null)
  useDismiss(open, setOpen, ref)
  const g = useGroupsNow()
  const shown = MESSAGES_TABS.find(t => t.id === tab) ?? MESSAGES_TABS[0]
  const elsewhere = MESSAGES_TABS.some(t => t.id !== shown.id && unread[t.id])
  const rows = open ? messagesMenuRows({ tab: shown.id, directUnread: unread.direct, groups: menuGroups(g) }) : []
  const pick = row => {
    setOpen(false)
    if (row.tab) onPick(row.tab)
    else location.hash = row.href
  }
  return (
    <div class="feed-mode-menu messages-tabs" ref={ref}>
      <button type="button" class="feed-mode-pill" aria-haspopup="menu" aria-expanded={open}
        aria-label={`Messages: ${shown.label}${elsewhere ? ", unread elsewhere" : ""}`} onClick={() => setOpen(!open)}>
        <span class="feed-mode-icon"><Icon d={TAB_ICON[shown.id]} />{elsewhere && <span class="messages-tab-dot" aria-hidden="true" />}</span>
        <span class="feed-mode-name">{shown.label}</span>
        <svg class="feed-mode-chevron" viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="3"
          stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
      </button>
      {open && <div class="feed-mode-list messages-menu" role="menu" aria-label="Messages">
        {rows.map(row => [
          row.id === ALL_GROUPS_ROW && rows.length > 2 && <div key="line" class="messages-menu-line" aria-hidden="true" />,
          <button key={row.id} type="button" role={row.tab ? "menuitemradio" : "menuitem"} aria-checked={row.tab ? !!row.current : undefined}
            class={row.current ? "on" : ""} onClick={() => pick(row)}>
            <Icon d={ROW_ICON[row.tab ?? "group"]} size={17} />
            <span class="messages-menu-name">{row.label}</span>
            {row.muted && <span class="messages-menu-muted" title="Muted"><Icon d={BELL_OFF} size={14} /><span class="sr-only">, muted</span></span>}
            {row.unread && <><span class="messages-menu-dot" aria-hidden="true" /><span class="sr-only">, unread</span></>}
            <span class="check" aria-hidden="true">{row.current ? "✓" : ""}</span>
          </button>,
        ])}
      </div>}
    </div>
  )
}

// The rows' icons: DM's bubble, a group's people, All groups a list.
const ROW_ICON = { direct: TAB_ICON.direct, group: TAB_ICON.groups, groups: "M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01" }
// GroupMuteMenu.jsx's bell-slash, kept here so its menu stays out of the boot bundle.
const BELL_OFF = "M8.7 3A6 6 0 0 1 18 8a21.3 21.3 0 0 0 .6 5M17 17H3s3-2 3-9a4.67 4.67 0 0 1 .3-1.7M10.3 21a1.94 1.94 0 0 0 3.4 0M2 2l20 20"

/** net/groups.js now, redrawn on every change and when a chat is seen or a mute changes. */
function useGroupsNow() {
  const [, tick] = useState(0)
  useEffect(() => { const f = () => tick(n => n + 1); const a = onGroups(f), b = onGroupSeen(f), c = onGroupMute(f); return () => { a(); b(); c() } }, [])
  return getGroups()
}
