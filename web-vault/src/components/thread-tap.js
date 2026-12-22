// A reply tapped on the thread screen (note detail): it goes to the centre, in one move (Logen 2026-12-22). So does a
// post of the same thread opened any other way: a quote of it, a notification. The feed is different: there a tapped
// reply goes to the tap line at the top, and a second tap opens this screen (feed-tap.js).
//   - the screen stays while the tap moves inside one thread (threadKey), so nothing is drawn again from empty;
//   - the landing at the thread's first post doesn't run again after a tap;
//   - once there, the reply holds its place as late replies land above it, until the reader scrolls;
//   - Back isn't a tap: the reader is put back where they were. The browser does that for the page, this for a pane.
import { useLayoutEffect, useRef } from "preact/hooks"
import { scrollerOf } from "./chat-scroll.js"
import { unfold } from "./chrome-fold.js"
import { holdSpot, readingSpot } from "./feed-stay.js"
import { scrollMove } from "./motion.js"
import { TAP_GAP, tapLine } from "./tap-line.js"

let shown = { key: null, ids: new Set() }

/** The key a thread screen for `id` is drawn under: the one on screen when `id` is a post of its thread, else `id`. */
export function threadKey(id) {
  if (!shown.ids.has(id)) shown = { key: id, ids: shown.ids }
  return shown.key
}

/** Is `id` a post of the thread on screen? */
export const inShownThread = id => shown.ids.has(id)

/** The posts of the thread on screen; none once it is left. The key stays: the next screen may be drawn already. */
export const threadShown = ids => { shown.ids = new Set(ids) }

/** The window y for the top of a `height` px post so it is centred between `top` (the tap line) and `bottom`. One too
 *  tall for that has its top on the tap line. */
export const centreLine = (height, top, bottom) => Math.max(top, Math.round((top + bottom - height) / 2))

const cardOf = (screen, id) => screen?.querySelector?.(`.note-card[data-note-id="${globalThis.CSS?.escape ? CSS.escape(id) : id}"]`)

/** What of the window the thread's posts show in: from the tap line to the tab bar (or the guest's bar), or in a desktop
 *  pane between its own sticky head and the reply box. */
function view(screen, pane) {
  if (pane) {
    const box = pane.getBoundingClientRect(), high = sel => pane.querySelector(sel)?.offsetHeight ?? 0
    const bar = screen.querySelector(".thread-bar")
    return { top: box.top + (bar?.offsetHeight ? tapLine(bar) : Math.max(high(".desk-back"), high(".desk-detail-head")) + TAP_GAP), bottom: box.bottom - high(".desk-reply") }
  }
  const bar = document.querySelector(".tabbar, .guest-bar")?.getBoundingClientRect()
  return { top: tapLine(screen.querySelector(".thread-bar")), bottom: bar?.height ? Math.min(innerHeight, bar.top) : innerHeight }
}

const depth = () => globalThis.history?.state?.nvDepth ?? 0 // nav-depth.js: Back lands on a lower one
const paneOf = screen => screen && scrollerOf(screen)

/** For the thread screen on the note `id`: -> { screen, onClick } for its <main>, and `tapped`, true
 *  once a reply was tapped: the landing at the first post is over. `ids`: every post in the thread. */
export function useReplyTap(id, ids) {
  const screen = useRef(null), tap = useRef(null), tapped = useRef(false), stop = useRef(() => {})
  // Where the reader was at each step, read while the page still shows it: before this draw, not after.
  const at = useRef({ id, depth: depth() }), spots = useRef(new Map()), back = useRef(false)
  if (at.current.id !== id) {
    const now = { id, depth: depth() }, pane = paneOf(screen.current)
    if (pane) spots.current.set(at.current.depth, { id: at.current.id, spot: readingSpot(screen.current, pane) })
    back.current = now.depth < at.current.depth
    at.current = now
  }
  useLayoutEffect(() => threadShown(ids), [ids.join()])
  useLayoutEffect(() => () => threadShown([]), [])
  const centre = ({ id: to, top: from }) => {
    stop.current()
    tapped.current = true
    unfold() // the bars come back with the same tap: the centre is measured with them
    const main = screen.current, card = cardOf(main, to)
    if (!card) return
    const pane = scrollerOf(card)
    let hold = () => {}
    // Where the centre is, read on every frame too: the bars may be coming back meanwhile.
    const line = r => { const { top, bottom } = view(main, pane); return centreLine(r.height, top, bottom) }
    const gap = () => {
      const r = cardOf(main, to)?.getBoundingClientRect()
      return r ? r.top - line(r) : null
    }
    const halt = scrollMove(pane, gap, {
      from: from == null ? undefined : from - line(card.getBoundingClientRect()), // a link: from where it is
      onEnd: finished => { const at = finished && cardOf(main, to)?.getBoundingClientRect().top; if (finished && at != null) hold = holdSpot(main, pane, { id: to, top: at }) },
    })
    stop.current = () => { halt(); hold() }
  }
  // The address changed inside the thread, and with it `id`: move once the redraw is in. Not on the first draw: a
  // thread opens at its first post.
  const first = useRef(true)
  useLayoutEffect(() => {
    const t = tap.current, opening = first.current
    tap.current = null
    first.current = false
    if (!opening && back.current) {
      tapped.current = true
      const pane = paneOf(screen.current), was = spots.current.get(at.current.depth)
      if (pane && was?.id === id && was.spot) stop.current = holdSpot(screen.current, pane, was.spot)
      else if (pane) centre({ id })
    } else if (!opening) centre(t?.id === id ? t : { id })
    return () => stop.current()
  }, [id])
  // After the card's own click (NoteCard openThread), which has set the address if the tap was one on the post itself.
  const onClick = e => {
    const card = e.target.closest?.(".note-card[data-note-id]"), to = card?.dataset.noteId
    if (!to || !screen.current?.contains(card) || e.metaKey || e.ctrlKey || !location.hash.startsWith(`#/thread/${to}`)) return
    if (e.target.closest("a, button, video, audio, input, textarea, .media-box :not(.media-one)")) return
    const t = { id: to, top: card.getBoundingClientRect().top }
    if (to === id) centre(t)
    else tap.current = t
  }
  return { screen, onClick, tapped }
}
