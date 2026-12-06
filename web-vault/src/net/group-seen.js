// Groups have no read marker on any relay, so this browser keeps one (Messages tabs, Logen 12-03): the newest message
// time seen in each group, per account. A group seen for the first time once it has loaded counts as read up to then,
// so nothing old lights up the dot. Moved out of components/MessagesTabs.jsx unchanged, so plain-JS callers (the
// Messages count, group notifications) can use it without the picker's JSX.
import { groupKey } from "./group-ref.js"

const SEEN_KEY = me => `nv-group-seen:${me}`

function readSeen(me, storage) {
  try { const v = JSON.parse(storage?.getItem(SEEN_KEY(me)) ?? "{}"); return v && typeof v === "object" ? v : {} } catch { return {} }
}
function writeSeen(me, seen, storage) {
  try { storage?.setItem(SEEN_KEY(me), JSON.stringify(seen)) } catch {}
}

const seenListeners = new Set()
export function onGroupSeen(cb) { seenListeners.add(cb); return () => seenListeners.delete(cb) }

/** What was seen in each of the account's groups: { [group key]: newest message time seen }. */
export const groupSeen = (me, storage = globalThis.localStorage) => readSeen(me, storage)

/** The group's chat was looked at with its newest message at `at`: read up to there. Never moves backwards. */
export function markGroupSeen(me, key, at, storage = globalThis.localStorage) {
  if (!me || !key || !Number.isFinite(at)) return
  const seen = readSeen(me, storage)
  if ((seen[key] ?? 0) >= at) return
  seen[key] = at
  writeSeen(me, seen, storage)
  for (const f of seenListeners) f()
}

/** The keys of the account's groups with a message from someone else newer than what was seen. `g` is getGroups().
 *  A message from someone in `blocked` never makes a group unread. */
export function unreadGroups(g, storage = globalThis.localStorage, blocked = new Set()) {
  const out = new Set()
  if (!g?.me) return out
  const seen = readSeen(g.me, storage)
  let seeded = false
  for (const e of g.entries ?? []) {
    const key = groupKey(e.ref), st = g.groups?.get(key)
    const theirs = st?.messages?.findLast?.(m => !m.mine && !blocked.has(m.from))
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
