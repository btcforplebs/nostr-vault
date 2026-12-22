// A reply tapped on the thread screen (note detail): it goes to the centre, in one move (Logen 2026-12-22). The feed is
// different: there a tapped reply goes to the tap line at the top, and a second tap opens this screen (feed-tap.js).
//   - the screen stays while the tap moves inside one thread (threadKey), so nothing is drawn again from empty;
//   - the landing at the thread's first post doesn't run again after a tap;
//   - once there, the reply holds its place as late replies land above it, until the reader scrolls.
import { useLayoutEffect, useRef } from "preact/hooks"
import { scrollerOf } from "./chat-scroll.js"
import { unfold } from "./chrome-fold.js"
import { holdSpot } from "./feed-stay.js"
import { scrollMove } from "./motion.js"
import { tapLine } from "./tap-line.js"

let shown = { key: null, ids: new Set() }

/** The key a thread screen for `id` is drawn under: the one on screen when `id` is a post of its thread, else `id`. */
export function threadKey(id) {
  if (!shown.ids.has(id)) shown = { key: id, ids: shown.ids }
  return shown.key
}

/** The posts of the thread on screen; none once it is left. The key stays: the next screen may be drawn already. */
export const threadShown = ids => { shown.ids = new Set(ids) }

/** The window y for the top of a `height` px post so it is centred between `top` (the tap line) and `bottom`. One too
 *  tall for that has its top on the tap line. */
export const centreLine = (height, top, bottom) => Math.max(top, Math.round((top + bottom - height) / 2))

const cardOf = (screen, id) => screen?.querySelector(`.note-card[data-note-id="${CSS.escape(id)}"]`)

/** What of the window the thread's posts show in: from the tap line to the tab bar, or the pane's own bottom. */
function view(screen, pane) {
  const top = tapLine(screen.querySelector(".thread-bar")), box = pane?.getBoundingClientRect()
  const tabs = pane ? null : document.querySelector(".tabbar")?.getBoundingClientRect()
  return { top: top + (box?.top ?? 0), bottom: Math.min(innerHeight, box?.bottom ?? Infinity, tabs?.height ? tabs.top : Infinity) }
}

/** For the thread screen on the note `id`: -> { screen, onClick } for its <main>, and `tapped`, true
 *  once a reply was tapped: the landing at the first post is over. `ids`: every post in the thread. */
export function useReplyTap(id, ids) {
  const screen = useRef(null), tap = useRef(null), tapped = useRef(false), stop = useRef(() => {})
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
      from: from - line(card.getBoundingClientRect()),
      onEnd: finished => { const at = finished && cardOf(main, to)?.getBoundingClientRect().top; if (finished && at != null) hold = holdSpot(main, pane, { id: to, top: at }) },
    })
    stop.current = () => { halt(); hold() }
  }
  // The tap changed the address, and with it `id`: move once the redraw is in. Any other change (Back) isn't a tap, and
  // the browser puts the page back where it was.
  useLayoutEffect(() => {
    const t = tap.current
    tap.current = null
    if (t?.id === id) centre(t)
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
