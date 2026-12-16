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
const justSent = (newest, me) => !!newest && ((newest.from === me && !!newest.pending) || (!!newest.mine && newest.state === "sending"))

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

/**
 * For a chat drawn in the page's own scroll (or a desk column's): `end` (a ref to the element after the last row) and
 * `thread` (a ref to the rows' box, each row with data-id). Call during render, before the rows draw; `key` resets it
 * (a new conversation opens at its newest), and so does the rows' box drawing again (back from the voice room).
 */
export function useChatScroll({ end, thread, rows, me, key }) {
  const atEnd = useRef(true)
  const anchor = useRef(null)
  const count = useRef(-1)
  const opened = useRef(undefined)
  const box = useRef(null)
  const lastTop = useRef(0)
  const toEnd = () => { const el = end.current; el?.scrollIntoView?.({ block: "end" }); atEnd.current = true; if (el) lastTop.current = topOf(el) }
  if (opened.current !== key) { opened.current = key; atEnd.current = true; count.current = -1 } // before this draw, not after
  useEffect(() => {
    // Captured: a desk column's own scroll doesn't reach window. Only your scroll UP that leaves the end behind unpins:
    // a picture or older history growing the chat after our own scroll to the end fires a scroll event too, and that
    // one must not count as you reading older messages.
    const look = () => {
      const el = end.current; if (!el) return
      const top = topOf(el), up = top < lastTop.current - 1
      lastTop.current = top
      if (endInView(el)) atEnd.current = true
      else if (up) atEnd.current = false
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
    watch.current = new ResizeObserver(() => { if (atEnd.current && box.current === el) toEnd() })
    watch.current.observe(el)
    if (el.parentElement) watch.current.observe(el.parentElement)
  })
  useEffect(() => () => watch.current?.disconnect(), [])
  // During render the page still shows the rows before this change: note the one being read and where it sits.
  const changed = rows.length !== count.current
  anchor.current = null
  if (changed && !atEnd.current && thread.current && typeof document !== "undefined") {
    const row = [...thread.current.querySelectorAll("[data-id]")].find(el => el.getBoundingClientRect().bottom > 0)
    if (row) anchor.current = { id: row.dataset.id, top: row.getBoundingClientRect().top }
  }
  const newest = rows.at(-1)
  useLayoutEffect(() => {
    if (rows.length === count.current) return
    count.current = rows.length
    if (followsEnd(atEnd.current, newest, me)) return toEnd()
    const a = anchor.current
    const el = a && thread.current?.querySelector(`[data-id="${globalThis.CSS?.escape ? CSS.escape(a.id) : a.id}"]`)
    if (el) { const d = el.getBoundingClientRect().top - a.top; if (Math.abs(d) >= 1) { const sc = scrollerOf(el); if (sc) sc.scrollTop += d; else scrollBy(0, d) } }
  })
}
