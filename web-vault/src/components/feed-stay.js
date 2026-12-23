// New notes go in while the reader stays put (Logen 2026-11-04): with Auto-load on and the Feed scrolled past its first
// post, what arrives is put in above and the post being read keeps its height, as on the iPhone (FeedStayPut). The
// browser's own scroll anchoring isn't relied on: iPhone Safari has none. Same pin as Back from a thread (feed-tap.js).
import { moving, onReaderScroll, scrollObject } from "./motion.js"

const PIN_MS = 5000 // held this long at most while the cards above draw (images, thread roots), or until the reader scrolls
/** Above this many pixels down, the reader is at the top: new notes just go in (the list grows upward). */
export const AT_TOP_PX = 80

/**
 * Do new notes wait behind the "New Posts" pill, or go straight in? (Logen 2026-11-28: at the top with Auto-load on, the
 * pill never shows; new posts just land at the top.) `autoLoad`: the Auto-load switch (always on for the feeds that
 * have none). `scrollTop`: how far the Feed is scrolled. `postOpen`: a post is open in place (feed-tap.js).
 * Auto-load off: always the pill. Auto-load on and at the top: never. Auto-load on and scrolled down: only while a post
 * is open in place, so the open post never moves (as before).
 */
export const holdBehindPill = ({ autoLoad, scrollTop, postOpen }) =>
  !autoLoad || (scrollTop >= AT_TOP_PX && !!postOpen)

const NOTE = "data-note-id"
const idOf = (el, attr) => el.getAttribute?.(attr) ?? (attr === NOTE ? el.dataset?.noteId : undefined) ?? null

/** The first post at least partly in view in `root` (the Feed's <main>), and its height: `{ id, top, attr }`, or null.
 *  `pane`: what the list scrolls in (FeedExtras feedScroller), null for the window. `attr`: what marks a row and holds
 *  its id (the Vault list's rows aren't notes: "data-row-id"). */
export function readingSpot(root, pane, { attr = NOTE } = {}) {
  const viewTop = pane ? pane.getBoundingClientRect().top : 0
  for (const el of root?.querySelectorAll?.(`[${attr}]`) ?? []) {
    const id = idOf(el, attr)
    if (!id) continue
    const r = el.getBoundingClientRect()
    if (r.bottom > viewTop) return { id, top: r.top, attr }
  }
  return null
}

/** How far to scroll so the post back at `spot.top` again: 0 when it is already there (or within a pixel). */
export const pinDelta = (spot, nowTop) => (Math.abs(nowTop - spot.top) >= 1 ? nowTop - spot.top : 0)

const selFor = spot => `[${spot.attr ?? NOTE}="${globalThis.CSS?.escape ? CSS.escape(spot.id) : spot.id}"]`

/** The pins alive right now. */
const live = new Set()

/**
 * Re-points every live pin at the row the reader is on now, at the height it is at now. The Feed calls this before it
 * grows its draw window: the growth resizes `main`, which wakes every pin's ResizeObserver, and a pin whose reader has
 * moved on would re-apply a spot they have left and pull the page back to it — the scroll jump a grow must never cause
 * (NV_WEB_FIX_SPECS_2026_11_10 check 3 / R4). Pinning what is in view now is what the pin was for anyway.
 */
export function rebasePins(root, pane) {
  for (const pin of [...live]) pin.rebase(root, pane)
}

/**
 * Puts the post `spot` back at its height in `root` and holds it there as the cards above it grow, until the reader
 * scrolls or PIN_MS passes. -> a stop function.
 */
export function holdSpot(root, pane, spot, { ms = PIN_MS } = {}) {
  // A tap or a jump to the top is moving the list: it goes first, and it reads where things are on every frame.
  if (moving(scrollObject(pane)) || !root?.querySelector?.(selFor(spot))) return () => {}
  let cur = { ...spot }
  const scroller = pane ?? globalThis
  // Looked up every time: `rebasePins` may move the pin to another row, and a row can be redrawn under the same id.
  const pin = () => {
    const el = root.querySelector(selFor(cur))
    if (!el || el.isConnected === false) return
    const d = pinDelta(cur, el.getBoundingClientRect().top)
    if (d) scroller.scrollBy?.({ top: d, behavior: "instant" })
  }
  pin()
  const grows = globalThis.ResizeObserver ? new ResizeObserver(pin) : null
  grows?.observe(root)
  const handle = { rebase(r, p) { const now = readingSpot(r ?? root, p ?? pane, { attr: cur.attr }); if (now) cur = now } }
  live.add(handle)
  let cap = 0, stopScroll = () => {}
  const done = () => { live.delete(handle); stopScroll(); grows?.disconnect(); clearTimeout(cap) }
  stopScroll = globalThis.addEventListener ? onReaderScroll(done) : () => {}
  cap = setTimeout(done, ms)
  cap?.unref?.() // node (the tests) only
  return done
}
