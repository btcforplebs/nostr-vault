// The feed's ceiling: a long session must not grow the DOM, the heap or the per-sync read without bound.
// 500 is ~5,000 scrolls of a phone feed and still under a second to read from Haven (41 nodes/note at 70b491cd:
// 500 notes ≈ 20,500 nodes if all were drawn, so the draw window below stays at 150).
// Two ends, two caps: notes joining at the top (a sync, a live note) push the oldest out; notes joining at the bottom
// (Older) push the newest out, because those are the ones the reader has scrolled away from. Capping the wrong end is
// what made Older throw away the page it had just read and fetch it again forever (NV_WEB_FIX_SPECS_2026_11_10 D1).
export const MAX_NOTES = 500
export const DRAW_NOTES = 150
/** How close to the bottom of what is drawn the reader has to be before another DRAW_NOTES are drawn. */
export const GROW_PX = 800
/** How many notes below the one being read a reload always leaves in the list. */
export const KEEP_BELOW = 100

/** Newest first, at most `max`: the drop happens at the bottom, which is exactly what "Older" re-reads.
 *  `protect`: a note id the reader is on — the list holds one note past it rather than delete what is being read. */
export function capNotes(notes, max = MAX_NOTES, { protect = null } = {}) {
  if (!Array.isArray(notes) || notes.length <= max) return notes
  if (protect) {
    const i = notes.findIndex(n => n?.id === protect)
    if (i >= max) return notes.slice(0, i + 1)
  }
  return notes.slice(0, max)
}

/** The same for notes joining at the bottom ("Older"): the newest are dropped instead, so the page just fetched stays
 *  and the next `until` (`notes.at(-1)`) moves on. `protect`: the note the reader is on is never dropped either. */
export function capOlder(notes, max = MAX_NOTES, { protect = null } = {}) {
  if (!Array.isArray(notes) || notes.length <= max) return notes
  const from = notes.length - max
  if (protect) {
    const i = notes.findIndex(n => n?.id === protect)
    if (i >= 0 && i < from) return notes.slice(i)
  }
  return notes.slice(from)
}

/** What reload() may ask Haven for: never more than the ceiling, whatever the reader has loaded. */
export const readLimit = (page, have, max = MAX_NOTES) => Math.min(max, Math.max(page, have))

/**
 * What the ceiling dropped off the top, as a stretch of time: `from` the list's own top once they went, `to` the newest
 * note this screen had shown (`seenTop`). A page read back may not put those in again above the reader (notShown); it
 * grows with each trim and starts over with the feed. -> { from, to }
 */
export const trimmedTop = (was, notes, seenTop) => {
  const from = notes?.[0]?.created_at
  return from === undefined ? was : { from: Math.min(was?.from ?? from, from), to: Math.max(was?.to ?? 0, seenTop) }
}

/** The notes of `read` that are not in `list` yet, whatever their time: a group of follows or a relay that answered
 *  late brings notes older than the newest one shown, and those used to stay out until the Feed was opened again
 *  (2026-12-24). Only what the ceiling dropped off the top (`trimmed`, trimmedTop) stays out. -> notes */
export function notShown(list, read, trimmed = null) {
  const held = new Set((list ?? []).map(n => n.id))
  return (read ?? []).filter(n => n?.id && !held.has(n.id) && !(trimmed && n.created_at >= trimmed.from && n.created_at <= trimmed.to))
}

/**
 * The notes an update may put in front of the reader, newest first and once each: `read`, a page read back from Haven,
 * less what is shown, what the ceiling trimmed (notShown) and what is older than the list's end (Older brings those);
 * and `live`, what a live subscription just handed us, new to this screen whatever its `created_at` ("the posts are not
 * dropping in", Logen 2026-11-10: a relay delivers late, and an author's clock can be behind). -> notes
 */
export function freshNotes({ list = [], read = [], live = [], trimmed = null } = {}) {
  const end = list?.at(-1)?.created_at ?? 0
  const out = new Map(notShown(list, read, trimmed).filter(n => n.created_at >= end).map(n => [n.id, n]))
  for (const n of live) if (n?.id) out.set(n.id, n)
  return [...out.values()].sort((a, b) => b.created_at - a.created_at)
}

/**
 * `fresh` joining `list` (newest first) at its place: a note can be older than the top and still be new (see
 * freshNotes), so it is merged by `created_at` instead of always being put on top, and nothing already shown is added
 * twice. The tail gives way at the ceiling, as capNotes does; `protect`: the note the reader is on. -> notes
 */
export function insertNotes(list, fresh, { max = MAX_NOTES, protect = null } = {}) {
  const base = list ?? []
  const have = new Set(base.map(n => n.id))
  const add = (fresh ?? []).filter(n => n?.id && !have.has(n.id)).sort((a, b) => b.created_at - a.created_at)
  if (!add.length) return base
  const out = []
  let i = 0, j = 0
  while (i < add.length || j < base.length) {
    // A tie keeps the list's own order: what is already on screen never moves under the reader.
    if (j >= base.length || (i < add.length && add[i].created_at > base[j].created_at)) out.push(add[i++])
    else out.push(base[j++])
  }
  return capNotes(out, max, { protect })
}

/** What the screen draws: the window, grown as the reader nears the bottom. */
export const drawNotes = (notes, shown = DRAW_NOTES, max = MAX_NOTES) => (notes ?? []).slice(0, Math.min(shown, max))

/** The next window size after one draw: a DRAW_NOTES step, never past the ceiling. */
export const nextDraw = (drawn, total, step = DRAW_NOTES, max = MAX_NOTES) => {
  if (drawn >= total) return drawn
  return Math.min(max, total, drawn + step)
}

/**
 * What a sync reload shows, without rebuilding the list. Haven's word for the page it answered, with the note objects
 * already on screen (a row keyed by note id stays put, so nothing above the reader is redrawn); a note Haven no longer
 * has goes; and the notes "Older" read past that page stay where they are.
 *
 * Notes this screen hasn't shown go in at their own place by time (notShown), so a late relay's posts appear between
 * the ones already there. `trimmed` (trimmedTop) keeps out the page the ceiling dropped off the top: without it, that
 * whole page goes back in above the reader. -> { notes, fresh, changed, cutTop: the ceiling dropped the newest }
 */
export function mergeReload(list, read, { max = MAX_NOTES, protect = null, trimmed = null } = {}) {
  const base = list ?? []
  const ids = new Set(read.map(n => n.id))
  const pageOldest = read.at(-1)?.created_at ?? 0
  const fresh = notShown(base, read, trimmed)
  const out = insertNotes(base.filter(n => n.created_at < pageOldest || ids.has(n.id)), fresh, { max: Infinity })
  const changed = !(out.length === base.length && out.every((n, i) => n.id === base[i].id))
  if (!changed) return { notes: base, fresh, changed, cutTop: false }
  // Which end gives way: the oldest, so the newest stay for the way back up, but never nearer than KEEP_BELOW notes past
  // the one being read: with the list cut right under it the page ends there, and the browser pulls the reader up.
  // Only for a reader who went Older past the ceiling, whose newest are gone already, in the bottom half of what
  // they have, do more of the newest go (capOlder; NV_WEB_FIX_SPECS_2026_11_10 check 6).
  const i = protect == null ? -1 : out.findIndex(n => n?.id === protect)
  const low = trimmed && protect != null && base.findIndex(n => n.id === protect) > base.length / 2
  const kept = low ? capOlder(out, max, { protect }) : out.slice(0, Math.max(max, i + 1 + KEEP_BELOW))
  return { notes: kept, fresh, changed, cutTop: kept[0]?.id !== out[0]?.id }
}
