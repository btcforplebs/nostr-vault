// A chat stays where you are reading (Messages UX check A3, 2026-11-18): it follows new messages to the bottom only
// while you are at the bottom, or when the newest is your own just sent. Scrolled up to read older ones, or after
// Open more, nothing moves you: the message you were reading stays where it was on screen, also in WebKit, which
// doesn't anchor scrolling by itself. The napplet (napplets/messages/index.html) follows the same rules.
// Opening a chat always ends at its newest message (Logen 12-16): cold, from the list, back from the voice room or
// Info (the rows draw again with the same count), and while late history, pictures or names grow the page under you,
// as long as you haven't scrolled up to read.
import { useEffect, useLayoutEffect, useRef } from "preact/hooks"

/** How close to the bottom (px) still counts as reading the newest messages. */
export const NEAR_END_PX = 160

/** Is this your own message just sent? A DM row (`from` + `pending`) or a group row (`mine` + state "sending"). */
export const justSent = (newest, me) => !!newest && ((newest.from === me && !!newest.pending) || (!!newest.mine && newest.state === "sending"))

/** Does the chat follow to the bottom after this change? `atEnd`: the reader was at the bottom before it. */
export const followsEnd = (atEnd, newest, me) => !!atEnd || justSent(newest, me)

/** The box the chat scrolls in: its nearest ancestor that scrolls (a desk pane's detail column), or null for the page. */
export function scrollerOf(el) {
  for (let p = el?.parentElement; p && p !== document.body && p !== document.documentElement; p = p.parentElement) {
    const y = getComputedStyle(p).overflowY
    if ((y === "auto" || y === "scroll") && p.scrollHeight > p.clientHeight) return p
  }
  return null
}

/** How far the chat holding `el` is scrolled (its scroll box's, or the page's). */
const topOf = el => { const sc = scrollerOf(el); return sc ? sc.scrollTop : globalThis.scrollY ?? 0 }

/** Is `end` (the element after the last row) within NEAR_END_PX of the bottom of what you see? */
export function endInView(end) {
  if (!end) return false
  const box = scrollerOf(end)
  const bottom = Math.min(globalThis.innerHeight ?? Infinity, box ? box.getBoundingClientRect().bottom : Infinity)
  return end.getBoundingClientRect().top <= bottom + NEAR_END_PX
}

/** The message box floats over the end of the chat and grows (a reply, photos, why messages wait): the end stops above it. */
function clearBox(end) {
  const h = end?.closest?.("main")?.querySelector(".dm-compose")?.offsetHeight
  if (h) end.style.setProperty("--box-h", `${h + 16}px`)
}

/**
 * For a chat drawn in the page's own scroll (or a desk column's): `end` (a ref to the element after the last row) and
 * `thread` (a ref to the rows' box, each row with data-id). Call during render, before the rows draw; `key` resets it
 * (a new conversation opens at its newest), and so does the rows' box drawing again (back from the voice room).
 * `rows` may be one page of the chat (chat-pages.js). `live`: they reach its newest message, so their end is the chat's.
 * `onEnd(atEnd)`: the reader left the bottom or came back to it. `onScroll()`: after each scroll.
 * -> { atEnd (a ref), toEnd() }
 */
export function useChatScroll({ end, thread, rows, me, key, live = true, onEnd = () => {}, onScroll = () => {} }) {
  const atEnd = useRef(true)
  const anchor = useRef(null)
  const drawn = useRef(null)
  const spot = useRef(null) // the row being read and its height on screen, scrolled up
  const now = useRef({})
  now.current = { live, onEnd, onScroll }
  const opened = useRef(undefined)
  const box = useRef(null)
  const lastTop = useRef(0)
  const toEnd = () => { const el = end.current; clearBox(el); el?.scrollIntoView?.({ block: "end" }); atEnd.current = true; if (el) lastTop.current = topOf(el) }
  if (opened.current !== key) { opened.current = key; atEnd.current = true; drawn.current = null; spot.current = null } // before this draw, not after
  useEffect(() => {
    // Captured: a desk column's own scroll doesn't reach window. Only your scroll UP that leaves the end behind unpins:
    // a picture or older history growing the chat after our own scroll to the end fires a scroll event too, and that
    // one must not count as you reading older messages.
    const look = () => {
      const el = end.current; if (!el) return
      const top = topOf(el), up = top < lastTop.current - 1
      lastTop.current = top
      const was = atEnd.current
      if (now.current.live && endInView(el)) atEnd.current = true
      else if (up) atEnd.current = false
      spot.current = atEnd.current ? null : readingRow(thread.current)
      if (was !== atEnd.current) now.current.onEnd(atEnd.current)
      now.current.onScroll()
    }
    addEventListener("scroll", look, { passive: true, capture: true })
    return () => removeEventListener("scroll", look, { capture: true })
  }, [])
  // The rows' box drew anew (first draw, or back from the voice room / Info): open at the newest, and keep there while
  // what's above grows (pictures, names, a strip) unless you scroll up. Its parent is watched too: the screen's head.
  const watch = useRef(null)
  useLayoutEffect(() => {
    const el = thread.current
    if (el === box.current) return
    box.current = el
    watch.current?.disconnect(); watch.current = null
    if (!el) return
    toEnd()
    if (typeof ResizeObserver === "undefined") return
    watch.current = new ResizeObserver(() => {
      if (box.current !== el) return
      if (atEnd.current) return toEnd()
      // Scrolled up: a picture or a name drawn late above the message being read doesn't move it (iPhone Safari).
      if (spot.current) keepAt(el, spot.current)
    })
    watch.current.observe(el)
    if (el.parentElement) watch.current.observe(el.parentElement)
  })
  useEffect(() => () => watch.current?.disconnect(), [])
  // During render the page still shows the rows before this change: note the one being read and where it sits. A page of
  // a fixed size changes without changing its length, so its ends are compared too.
  const sig = `${rows.length}|${rows[0]?.id}|${rows.at(-1)?.id}`
  const changed = sig !== drawn.current
  anchor.current = changed && !atEnd.current && typeof document !== "undefined" ? readingRow(thread.current) : null
  const newest = rows.at(-1)
  useLayoutEffect(() => {
    if (sig === drawn.current) return
    drawn.current = sig
    if (live && followsEnd(atEnd.current, newest, me)) return toEnd()
    if (anchor.current && keepAt(thread.current, anchor.current)) spot.current = anchor.current
  })
  return { atEnd, toEnd }
}

/** The row in the middle of what you see (each has data-id), and its height on screen. Not the first in view: older
 *  private messages can land between those at the top (their wraps are dated up to two days off). */
function readingRow(thread) {
  let row = null
  for (const el of thread?.querySelectorAll("[data-id]") ?? []) {
    const r = el.getBoundingClientRect()
    if (r.bottom <= 0) continue
    if (row && r.top > innerHeight / 2) break
    row = { id: el.dataset.id, top: r.top }
  }
  return row
}

/** Scrolls so row `spot` is back at its height. -> false when it isn't drawn any more */
function keepAt(thread, spot) {
  const el = thread?.querySelector(`[data-id="${globalThis.CSS?.escape ? CSS.escape(spot.id) : spot.id}"]`)
  if (!el) return false
  const d = el.getBoundingClientRect().top - spot.top
  if (Math.abs(d) >= 1) { const sc = scrollerOf(el); if (sc) sc.scrollTop += d; else scrollBy(0, d) }
  return true
}
