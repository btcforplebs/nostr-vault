// Messages' two tabs (Logen 12-03), picked from the top-left pill as the Feed's feeds are: Direct (one-to-one and multi-person rooms) and Groups (relay groups). Which tab
// shows is remembered across visits, and a tab with something unread wears a dot. Groups have no read marker on any
// relay, so this browser keeps one: the newest message time seen in each group, per account. A group seen for the
// first time once it has loaded counts as read up to then, so nothing old lights up the dot.
import { useEffect, useRef, useState } from "preact/hooks"
import { Icon, useDismiss } from "./FeedPickerMenu.jsx"
import { groupKey } from "../net/group-ref.js"

export const MESSAGES_TABS = [{ id: "direct", label: "Direct" }, { id: "groups", label: "Groups" }]
const TAB_KEY = "nv-messages-tab"
const SEEN_KEY = me => `nv-group-seen:${me}`

/** The saved tab, or Direct for anything else (nothing saved, an old value, no storage). */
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

function readSeen(me, storage) {
  try { const v = JSON.parse(storage?.getItem(SEEN_KEY(me)) ?? "{}"); return v && typeof v === "object" ? v : {} } catch { return {} }
}
function writeSeen(me, seen, storage) {
  try { storage?.setItem(SEEN_KEY(me), JSON.stringify(seen)) } catch {}
}

const seenListeners = new Set()
export function onGroupSeen(cb) { seenListeners.add(cb); return () => seenListeners.delete(cb) }

/** The group's chat was looked at with its newest message at `at`: read up to there. Never moves backwards. */
export function markGroupSeen(me, key, at, storage = globalThis.localStorage) {
  if (!me || !key || !Number.isFinite(at)) return
  const seen = readSeen(me, storage)
  if ((seen[key] ?? 0) >= at) return
  seen[key] = at
  writeSeen(me, seen, storage)
  for (const f of seenListeners) f()
}

/** The keys of the account's groups with a message from someone else newer than what was seen. `g` is getGroups(). */
export function unreadGroups(g, storage = globalThis.localStorage) {
  const out = new Set()
  if (!g?.me) return out
  const seen = readSeen(g.me, storage)
  let seeded = false
  for (const e of g.entries ?? []) {
    const key = groupKey(e.ref), st = g.groups?.get(key)
    const theirs = st?.messages?.findLast?.(m => !m.mine)
    if (!theirs) continue
    if (!(key in seen)) {
      // First sight: only once loaded, so a half-read history isn't taken as everything there was.
      if (st.loaded) { seen[key] = st.messages.at(-1).at; seeded = true }
      continue
    }
    if (theirs.at > seen[key]) out.add(key)
  }
  if (seeded) writeSeen(g.me, seen, storage)
  return out
}

/** unreadGroups, redrawn when a chat is looked at. */
export function useUnreadGroups(g) {
  const [, tick] = useState(0)
  useEffect(() => onGroupSeen(() => tick(n => n + 1)), [])
  return unreadGroups(g)
}

// Direct's speech bubble and Groups' people (the Feed picker's replies and following icons).
export const TAB_ICON = {
  direct: "M21 11.5a8.4 8.4 0 0 1-9 8.4 8.6 8.6 0 0 1-3.8-.9L3 21l1.9-5.2A8.4 8.4 0 0 1 12 3.5a8.4 8.4 0 0 1 9 8z",
  groups: "M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM2 21v-1a6 6 0 0 1 12 0v1M16 3.1a4 4 0 0 1 0 7.8M22 21v-1a6 6 0 0 0-4-5.6",
}

/** Direct | Groups as the Feed's picker (Logen 12-03): the top-left pill, icon + name + chevron, opening a menu of
 *  the two, with the Feed picker's look (feed-mode-* in feeds.css). A tab with something unread wears a dot in the
 *  menu, and the pill wears one while the tab not shown has something unread, so it isn't missed. */
export function MessagesTabs({ tab, onPick, unread = {} }) {
  const [open, setOpen] = useState(false)
  const ref = useRef(null)
  useDismiss(open, setOpen, ref)
  const shown = MESSAGES_TABS.find(t => t.id === tab) ?? MESSAGES_TABS[0]
  const elsewhere = MESSAGES_TABS.some(t => t.id !== shown.id && unread[t.id])
  return (
    <div class="feed-mode-menu messages-tabs" ref={ref}>
      <button type="button" class="feed-mode-pill" aria-haspopup="menu" aria-expanded={open}
        aria-label={`Messages: ${shown.label}${elsewhere ? ", unread in the other tab" : ""}`} onClick={() => setOpen(!open)}>
        <span class="feed-mode-icon"><Icon d={TAB_ICON[shown.id]} />{elsewhere && <span class="messages-tab-dot" aria-hidden="true" />}</span>
        <span class="feed-mode-name">{shown.label}</span>
        <svg class="feed-mode-chevron" viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="3"
          stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
      </button>
      {open && <div class="feed-mode-list" role="menu" aria-label="Messages">
        {MESSAGES_TABS.map(t => (
          <button key={t.id} type="button" role="menuitemradio" aria-checked={shown.id === t.id} class={shown.id === t.id ? "on" : ""}
            onClick={() => { setOpen(false); onPick(t.id) }}>
            <Icon d={TAB_ICON[t.id]} size={17} /><span>{t.label}{unread[t.id] && <><span class="messages-tab-dot" aria-hidden="true" /><span class="sr-only">, unread</span></>}</span>
            <span class="check" aria-hidden="true">{shown.id === t.id ? "✓" : ""}</span>
          </button>
        ))}
      </div>}
    </div>
  )
}
