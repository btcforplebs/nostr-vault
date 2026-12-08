// Swipe left on a message to reply (Logen ca5d3a4d, iMessage / Apple DMThreadView): the bubble follows the finger,
// a reply arrow fades in on its right, and past SWIPE_AT it is armed (the arrow fills, a short buzz where the phone
// has one). Let go while armed and the reply starts; before it, the bubble springs back and nothing happens.
// - Touch and pen: pointer events. The bubble is `touch-action: pan-y`, so up/down still scrolls the thread natively;
//   a move counts as a swipe only once it goes left more than up or down (AXIS_LOCK), and anything else is left alone.
// - Trackpad: a two-finger sideways swipe arrives as wheel events with deltaX. A mouse drag never swipes, so selecting
//   text with a mouse or trackpad click-drag still works.
// - A tap is still a tap: a swipe swallows only the click that ends it.
import { useEffect, useRef, useState } from "preact/hooks"

/** How far left (px) arms the reply. */
export const SWIPE_AT = 56
/** The furthest the bubble moves; past SWIPE_AT it moves at a third of the finger's pace. */
export const SWIPE_MAX = 84
/** Movement before the swipe decides between sideways and up/down. */
export const AXIS_LOCK = 8
/** A trackpad swipe has ended once no wheel event came for this long. */
export const WHEEL_END_MS = 140

/** Finger travel -> how far the bubble sits left (>= 0): 1:1 up to SWIPE_AT, then damped, capped at SWIPE_MAX. */
export function swipeOffset(dx) {
  const left = Math.max(0, -dx)
  return left <= SWIPE_AT ? left : Math.min(SWIPE_MAX, SWIPE_AT + (left - SWIPE_AT) / 3)
}

/** Decide the axis once the move passed AXIS_LOCK: "swipe" when it goes left more than up/down, "scroll" otherwise
 *  (up/down, or right), null while it's still too small to tell. */
export function lockAxis(dx, dy) {
  if (Math.hypot(dx, dy) < AXIS_LOCK) return null
  return dx < 0 && Math.abs(dx) > Math.abs(dy) ? "swipe" : "scroll"
}

const buzz = () => { try { globalThis.navigator?.vibrate?.(10) } catch {} }

/** -> { offset (px left), armed, active, ref (for the bubble), bind (its pointer props) }. `onReply` null: no swipe. */
export function useSwipeReply(onReply) {
  const [offset, setOffset] = useState(0)
  const [active, setActive] = useState(false)
  const g = useRef({ id: null, x: 0, y: 0, axis: null, swallow: false, wheel: 0, timer: null, armed: false })
  const el = useRef(null)
  const reply = useRef(onReply)
  reply.current = onReply
  const enabled = !!onReply

  const show = px => {
    const armed = px >= SWIPE_AT
    if (armed && !g.current.armed) buzz()
    g.current.armed = armed
    setOffset(px)
  }
  const finish = () => {
    const s = g.current
    const fire = s.armed
    s.id = null; s.axis = null; s.armed = false; s.wheel = 0
    setActive(false); setOffset(0)
    if (fire) reply.current?.()
  }

  // A trackpad's sideways swipe. Non-passive so it can keep the page (and the browser's back swipe) still while it is
  // a reply swipe; an up/down scroll is never touched.
  useEffect(() => {
    const node = el.current
    if (!enabled || !node) return
    const onWheel = e => {
      const s = g.current
      if (e.ctrlKey || Math.abs(e.deltaX) <= Math.abs(e.deltaY)) { if (!s.wheel) return }
      // deltaX > 0: the fingers went left (the content would scroll right).
      const next = Math.max(0, s.wheel + (e.deltaMode === 1 ? e.deltaX * 16 : e.deltaX))
      if (!s.wheel && next <= 0) return
      e.preventDefault()
      s.wheel = next
      setActive(true)
      show(swipeOffset(-next))
      clearTimeout(s.timer)
      s.timer = setTimeout(finish, WHEEL_END_MS)
    }
    node.addEventListener("wheel", onWheel, { passive: false })
    return () => { node.removeEventListener("wheel", onWheel); clearTimeout(g.current.timer) }
  }, [enabled])

  const bind = !enabled ? {} : {
    onPointerDown: e => {
      if (e.pointerType === "mouse" || !e.isPrimary) return
      const s = g.current
      s.id = e.pointerId; s.x = e.clientX; s.y = e.clientY; s.axis = null; s.swallow = false
    },
    onPointerMove: e => {
      const s = g.current
      if (s.id !== e.pointerId || s.axis === "scroll") return
      const dx = e.clientX - s.x, dy = e.clientY - s.y
      if (!s.axis) {
        s.axis = lockAxis(dx, dy)
        if (s.axis !== "swipe") return
        s.swallow = true
        setActive(true)
        try { e.currentTarget.setPointerCapture?.(e.pointerId) } catch {}
      }
      show(swipeOffset(dx))
    },
    onPointerUp: e => { if (g.current.id === e.pointerId) { if (g.current.axis === "swipe") finish(); else g.current.id = null } },
    onPointerCancel: e => { if (g.current.id === e.pointerId) { g.current.armed = false; finish() } },
    // The click a swipe ends with opens nothing inside the bubble (a link, a name, a photo).
    onClickCapture: e => { if (g.current.swallow) { g.current.swallow = false; e.preventDefault(); e.stopPropagation() } },
  }
  return { offset, armed: offset >= SWIPE_AT, active, ref: el, bind, swiping: () => g.current.axis === "swipe" || g.current.wheel > 0 }
}
