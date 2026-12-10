// What a joined group asks its relay for while its chat isn't on screen (runtime weight round 2, RESEARCH/
// NV_WEB_RUNTIME_WEIGHT_2026_12_10.md #3). Every visit used to read each joined group's whole recent history: kind 9
// limit 200, kinds 7+5 limit 500 and kind 9005 limit 100, with no `since`. That was 74% of a second visit's relay events
// (4,128 of 5,555) and 35 of its 52 open subscriptions, for groups nobody opened.
// Now a group not on screen asks only for what its row, its unread dot and its notifications need:
// - the last RECENT messages, always: the row's last line, and a base for the unread dot (group-seen.js, which looks
//   for the newest message from someone else and not blocked) and for notifications (group-notify.js), so a quiet
//   group keeps both (Tom, nv-parity 56ea6f1d);
// - the chat (kind 9) and admins' deletes (kind 9005) since the newest message this browser has already seen there
//   (saved per account here, never the events themselves): everything new, not only the last RECENT.
// The full history (the three filters above) is read only while the chat is open (groups.js readGroupChat).
import { contentFilter, reactionFilter, GROUP_KINDS } from "./group-ref.js"
import { moderationFilter, ADMIN_KINDS } from "./group-admin.js"

/** How many of the newest messages the background REQ always reads (and all it reads the first time). */
export const RECENT = 20
export const FIRST_WINDOW = RECENT
/** At most this many messages since the saved time (a week away from a busy group). */
export const SINCE_CAP = 200

const KEY = me => `nv-group-sync:${me}`

/** { [group key]: newest chat event time this browser has seen }, for `me`. */
export function loadSyncMarks(me, storage = globalThis.localStorage) {
  if (!me) return {}
  try { const v = JSON.parse(storage?.getItem(KEY(me)) ?? "{}"); return v && typeof v === "object" && !Array.isArray(v) ? v : {} } catch { return {} }
}

export function saveSyncMarks(me, marks, storage = globalThis.localStorage) {
  if (!me) return
  try { storage?.setItem(KEY(me), JSON.stringify(marks)) } catch {}
}

/** `marks` with `key` moved up to `at` (never back, never past `now`: a message dated ahead can't hide newer ones). */
export function bumpMark(marks, key, at, now = Math.floor(Date.now() / 1000)) {
  if (!key || !Number.isFinite(at)) return false
  const t = Math.min(at, now)
  if ((marks[key] ?? 0) >= t) return false
  marks[key] = t
  return true
}

/** A joined group's REQ while its chat isn't open. `since`: the saved mark, or undefined the first time. `since` is
 *  inclusive on relays, so a message in the same second as the mark is read again (deduped), never missed. */
export function backgroundFilters(ref, since) {
  const known = Number.isFinite(since) && since > 0
  const window = known ? { limit: SINCE_CAP, since } : { limit: RECENT }
  return [
    contentFilter(ref, { limit: RECENT }),
    ...(known ? [contentFilter(ref, window)] : []),
    { kinds: [ADMIN_KINDS.deleteEvent], "#h": [ref.id], ...window },
  ]
}

/** The open chat's REQ: its history, reactions and admins' deletes (as every visit used to ask for each joined group). */
export const historyFilters = ref => [contentFilter(ref), reactionFilter(ref), moderationFilter(ref)]

/** A kind the background REQ moves the mark for. */
export const marksSync = ev => ev?.kind === GROUP_KINDS.chat
