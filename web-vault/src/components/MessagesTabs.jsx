// Messages' two tabs (Logen 12-03): Direct (one-to-one and multi-person rooms) and Groups (relay groups). Which tab
// shows is remembered across visits, and a tab with something unread wears a dot. Groups have no read marker on any
// relay, so this browser keeps one: the newest message time seen in each group, per account. A group seen for the
// first time once it has loaded counts as read up to then, so nothing old lights up the dot.
import { useEffect, useState } from "preact/hooks"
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
/** The tab shown, the same on every Messages surface on the page; picking one remembers it. */
export function useMessagesTab() {
  const [tab, set] = useState(savedMessagesTab)
  useEffect(() => { const f = t => set(t); tabListeners.add(f); return () => tabListeners.delete(f) }, [])
  const pick = t => { if (!MESSAGES_TABS.some(x => x.id === t)) return; saveMessagesTab(t); for (const f of tabListeners) f(t) }
  return [tab, pick]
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

/** The two tabs, each with its dot when it has something unread. */
export function MessagesTabs({ tab, onPick, unread = {} }) {
  return (
    <div class="segmented messages-tabs" role="tablist" aria-label="Messages">
      {MESSAGES_TABS.map(t => (
        <button key={t.id} type="button" role="tab" aria-selected={tab === t.id} class={tab === t.id ? "on" : ""} onClick={() => onPick(t.id)}>
          {t.label}{unread[t.id] && <><span class="messages-tab-dot" aria-hidden="true" /><span class="sr-only">, unread</span></>}
        </button>
      ))}
    </div>
  )
}
