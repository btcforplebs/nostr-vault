// The Feed's open post and where the reader was, kept for the page load: the phone's Feed screen is unmounted while a
// thread is open, and Back draws it again. As on the iPhone, Back finds the list where it was left, with the post that
// was opened still open.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { unfold } from "./chrome-fold.js"
import { SIZES, feedLook, feedMove } from "./feed-morph.js"
import { moving, onReaderScroll, scrollObject, settled, stopMove } from "./motion.js"
import { feedLine, fitTapRoom, tapLine } from "./tap-line.js"

const PIN_MS = 5000 // the spot is held this long at most as the list draws again
let kept = { openId: null }
const spots = new Map() // feed key -> { id, top }: the first post at or under the tap line, and its window y
export const forgetFeedTap = () => { kept = { openId: null }; spots.clear() } // tests

/** The spot saved for `key` (the first note at or under the tap line, and its y), or null. The Feed reads it to open
 *  its draw window wide enough to hold that note: a note that is not drawn cannot be pinned, and Back would land at the
 *  top of the list instead of where the reader was. */
export const savedFeedSpot = key => spots.get(key) ?? null

/** Is a post open in place in the Feed on screen now? New notes don't go in above it while one is (the iPhone holds auto-load). */
export const feedPostOpen = () => !!kept.openId && !!globalThis.document?.querySelector("[data-tap-open]")

const head = () => document.querySelector(".feed-head")
const lineOf = id => document.querySelector(`.condensed[data-note-id="${CSS.escape(id)}"]`)
const openOf = id => document.querySelector(`[data-tap-open="${CSS.escape(id)}"]`)

/**
 * The open post's id and the tap that opens one. One tap is one move, on one spring (motion.js MOVE, the iPhone's
 * FeedTapOpen): the card opens downward, the post that was open closes, the bars come back, and the tapped
 * post's top travels from where it was tapped to the tap line. A finger stops the travel; the sizes finish. The desktop
 * layout does the same in the pane its list scrolls in (Logen 2026-12-22: it should match the phone).
 */
export function useFeedTap() {
  const [openId, setOpenId] = useState(kept.openId)
  const tap = useRef(null)
  const open = id => {
    const was = kept.openId
    // How the list looks now, read before the redraw: the tapped line, and the open post about to become a line.
    tap.current = globalThis.document && { id, was, look: feedLook(lineOf(id), was && was !== id ? openOf(was) : null) }
    kept = { openId: id }
    setOpenId(id)
  }
  useLayoutEffect(() => {
    const t = tap.current
    tap.current = null
    const el = t && openOf(t.id)
    if (!el) return
    const pane = el.closest(".desk-list"), main = el.closest("main")
    fitTapRoom(main) // so a post near the end can get there
    feedMove(t.look ?? { tops: new Map() }, { el, line: t.look?.open ? lineOf(t.was) : null, pane, to: feedLine(pane) })
    unfold()
  }, [openId])
  return [openId, open]
}

/**
 * Keeps where the reader is in the feed `key` (on the phone layout) and puts it back when the Feed is drawn again:
 * the first post at or under the tap line, at the same height. `ready`: the rows are drawn.
 */
export function useFeedSpot(key, ready) {
  // The spot to put back, taken once per feed shown; nothing is saved over it until it has been put back.
  const want = useRef({ key: null, spot: null, pinning: false })
  if (want.current.key !== key) want.current = { key, spot: spots.get(key) ?? null, pinning: false }
  // A thread's root can draw a moment after the rows: wait that long for the post, then give up on it.
  useEffect(() => {
    const w = want.current
    const t = setTimeout(() => { if (w.spot) w.spot = null }, PIN_MS)
    return () => clearTimeout(t)
  }, [key])
  useEffect(() => {
    const w = want.current, p = w.spot
    if (!ready || !p || document.querySelector(".desk-app")) return
    const el = document.querySelector(`main.screen [data-note-id="${CSS.escape(p.id)}"]`)
    if (!el) return
    w.spot = null
    w.pinning = true
    // Put back each time the list above it grows (thread roots and images landing), until the reader scrolls.
    const pin = () => { fitTapRoom(el.closest("main")); const d = el.getBoundingClientRect().top - p.top; if (el.isConnected && Math.abs(d) >= 1) scrollTo({ top: scrollY + d, behavior: "instant" }) }
    pin()
    const grows = globalThis.ResizeObserver ? new ResizeObserver(pin) : null
    grows?.observe(el.closest("main") ?? document.body)
    const done = () => { stop(); grows?.disconnect(); clearTimeout(cap); w.pinning = false }
    const stop = onReaderScroll(done)
    const cap = setTimeout(done, PIN_MS)
  })
  useEffect(() => {
    if (!globalThis.addEventListener) return
    let raf = 0, late = () => {}
    const save = () => {
      raf = 0
      if (moving(scrollObject(null))) return void (late = settled(on)) // drawn away from where it is until the move ends
      const w = want.current
      if (w.spot || w.pinning || !/^#\/?(feed)?(\?|$)/.test(location.hash) || document.querySelector(".desk-app")) return
      const line = tapLine(head())
      // While a stopped move's sizes finish, only the open post stays where it is drawn: the rows above it are on their way.
      const open = kept.openId && moving(SIZES) ? openOf(kept.openId)?.querySelector("[data-note-id]") : null
      const row = open ?? [...document.querySelectorAll("main.screen [data-note-id]")].find(e => e.getBoundingClientRect().bottom > line)
      if (row) spots.set(key, { id: row.dataset.noteId, top: row.getBoundingClientRect().top })
    }
    const on = () => { if (!raf) raf = requestAnimationFrame(save) }
    // A tap may open a thread before the move ends: it stops the move, as a finger does, and the spot is saved before the
    // address changes. A click with no touch (VoiceOver, a script) stops nothing by itself.
    const onClick = () => { stopMove(scrollObject(null)); save() }
    addEventListener("scroll", on, { passive: true })
    addEventListener("click", onClick, true)
    return () => { removeEventListener("scroll", on); removeEventListener("click", onClick, true); cancelAnimationFrame(raf); late() }
  }, [key])
}
