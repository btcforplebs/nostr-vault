// Which messages of a chat are drawn, and what is new below them: the pure half of components/chat-pages.js.

/** Messages in one page. */
export const CHAT_PAGE = 50

/** Where a row is in the chat, also once it is gone. */
export const mark = r => (r ? { at: r.at, id: r.id } : null)
const before = (r, m) => r.at < m.at || (r.at === m.at && r.id < m.id)
/** The first row not before mark `m`, or -1. */
const indexFrom = (rows, m) => rows.findIndex(r => !before(r, m))

/** Which of `rows` (oldest first) are drawn -> { start, stop }. `from` / `to`: marks of the first and last row drawn; null
 *  from: the newest page, whatever arrives; null to: up to the newest. */
export function pageOf(rows, { from = null, to = null } = {}, size = CHAT_PAGE) {
  let stop = rows.length
  if (to) {
    // By place, not from the end: a message of yours that didn't go sits last with an older time.
    const i = rows.findIndex(r => !before(r, to) && r.id !== to.id)
    if (i >= 0) stop = i
  }
  const i = from ? indexFrom(rows, from) : -1
  return { start: i >= 0 && i < stop ? i : Math.max(0, stop - size), stop }
}

/** The page around row `i`: half before it, half after. -> { from, to } */
export function pageAround(rows, i, size = CHAT_PAGE) {
  const half = Math.floor(size / 2), last = i + half
  return { from: mark(rows[Math.max(0, i - half)]), to: last >= rows.length - 1 ? null : mark(rows[last]) }
}

/** What the reader has seen at the bottom: the newest time, and the messages of that second. */
export function seenUpTo(rows) {
  const at = rows.reduce((n, r) => Math.max(n, r.at), 0)
  return { at, ids: new Set(rows.filter(r => r.at === at).map(r => r.id)) }
}
/** Did someone else write after `seen`? */
export const hasNewer = (rows, seen, mine) => rows.some(r => !mine(r) && (r.at > seen.at || (r.at === seen.at && !seen.ids.has(r.id))))
