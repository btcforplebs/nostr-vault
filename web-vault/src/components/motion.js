// The web app's one motion engine, the twin of the iPhone's MotionStage (PLANS/NV_ANIMATION_ENGINE_PARKED.md). Every
// scripted move goes through it, so moves never stack:
//   - one move per object: a new move on the same object (the page, a pane, the bars, the open post) stops the old one
//     and starts from where the object is now;
//   - a finger, the wheel or a key always stops a scroll, and nothing starts it again;
//   - Reduce Motion: nothing travels. The object is put where it was going, at once.
// The five speeds are here and, for CSS, in styles/tokens.css (--press, --fade, --move, --pop, --loop).

/** Springs, as SwiftUI names them: response in seconds, damping as a fraction. Move is the feed tap's: anything that
 *  travels or changes size. Pop: likes, reposts, zaps, badges, the quick menus. */
export const MOVE = { response: 0.36, damping: 0.92 }
export const POP = { response: 0.28, damping: 0.62 }

export const reducedMotion = () => !!globalThis.matchMedia?.("(prefers-reduced-motion: reduce)").matches

/** Calls `fn` once the reader takes over the scroll (a touch, the wheel, a key); returns a stop. */
export function onReaderScroll(fn) {
  const evs = ["touchstart", "wheel", "keydown", "mousedown"]
  const on = () => { stop(); fn() }
  const stop = () => evs.forEach(e => removeEventListener(e, on, true))
  evs.forEach(e => addEventListener(e, on, { capture: true, passive: true }))
  return stop
}

/** How far a spring still is from its target `t` seconds in, having started 1 away and at rest. */
export function springLeft(t, { response, damping: z } = MOVE) {
  const w = 2 * Math.PI / response, wd = w * Math.sqrt(1 - z * z)
  return Math.exp(-z * w * t) * (Math.cos(wd * t) + (z * w / wd) * Math.sin(wd * t))
}

/** Seconds until a spring stays within `eps` of its target. */
export const springTime = ({ response, damping } = MOVE, eps = 0.001) => Math.log(1 / (eps * Math.sqrt(1 - damping * damping))) / (damping * 2 * Math.PI / response)

const running = new Map() // object -> its move: { stop, step(now) }
let raf = 0

/** Is a move running on `object` now? */
export const moving = object => running.has(object)
/** Stops the move on `object` where it is. */
export const stopMove = object => running.get(object)?.stop()

// One frame callback and one clock for every move, in the order they started: a scroll started after a post's sizes
// reads them as they are in that frame, and never ends before them, however few frames the browser gives us.
const tick = () => {
  raf = 0
  const now = performance.now()
  try { for (const m of [...running.values()]) m.step(now) } finally { wake() }
}
const wake = () => { if (!raf && running.size) raf = requestAnimationFrame(tick) }

/**
 * Moves `object`: `frame(left)` is told how much of the way is left, 1 at once, before the browser paints, then down to
 * exactly 0. A move already running on `object` is stopped first. `finger`: the reader's touch, wheel or key stops it,
 * and so does going to another page: a scroll is for the page it started on.
 * `onEnd(finished)`: false when it was stopped.
 * -> its stop: the object stays where it is.
 */
export function move(object, frame, { spring = MOVE, finger = false, onEnd, reduce = reducedMotion() } = {}) {
  stopMove(object)
  if (reduce || !globalThis.requestAnimationFrame) { frame(0); onEnd?.(true); return () => {} }
  const t0 = performance.now(), time = springTime(spring)
  let off = () => {}, over = false
  const end = finished => {
    if (over) return
    over = true
    off()
    if (running.get(object) === self) running.delete(object)
    onEnd?.(finished)
  }
  const self = {
    stop: () => end(false),
    step(now) {
      if (over) return
      const t = (now - t0) / 1000
      try { frame(t < time ? springLeft(t, spring) : 0) } catch (e) { end(false); throw e } // the others go on
      if (t >= time) end(true)
    },
  }
  running.set(object, self)
  if (finger && globalThis.addEventListener) {
    const offReader = onReaderScroll(self.stop)
    addEventListener("hashchange", self.stop)
    off = () => { offReader(); removeEventListener("hashchange", self.stop) }
  }
  frame(1)
  wake()
  return self.stop
}

/** What a scroll moves: `pane`, or the window when it is null. It is also the object the move is kept under. */
export const scrollObject = pane => pane ?? globalThis

/**
 * Scrolls `pane` (null: the window) until `gap()` is 0: the px still to go, down the page positive, read again on every
 * frame. So the move ends in the right place whatever grows or closes on the way. It starts `from` px away (where the
 * thing was on screen before the redraw), else from where it is. `gap()` null: the thing is gone, and the move stops.
 */
export function scrollMove(pane, gap, { from = gap(), onEnd } = {}) {
  const object = scrollObject(pane)
  if (from == null) return () => {}
  return move(object, left => {
    const now = gap()
    if (now == null) return stopMove(object)
    const by = now - from * Math.max(0, left) // the spring's last hair past the end would be a visible pixel back
    if (Math.abs(by) >= 0.1) object.scrollBy?.({ top: by, behavior: "instant" })
  }, { finger: true, onEnd })
}

/** Back to the top of `pane`, or of the window when it is null. */
export const scrollToTop = pane => scrollMove(pane, () => -(pane ? pane.scrollTop : globalThis.scrollY ?? 0))
