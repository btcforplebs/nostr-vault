// Video speed, jumps and swipe-to-seek for the lightbox, the Vault viewer and Reels (VideoExtras.jsx), per
// RESEARCH/NV_VIDEO_CONTROLS_2026_12_05.md with Logen's calls: jumps of 10 s, the iPhone's speed list
// (VideoPlayerControls.swift), and two swipe rules. Rule 1 ("swipe"): where nothing pages sideways (Reels, a single
// video) a plain sideways swipe seeks. Rule 2 ("hold"): where a sideways swipe pages (the lightbox, the Vault viewer)
// a quick swipe still pages; hold still about 0.3 s, then slide, to seek. Live gets none of it, only a LIVE badge.
// No JSX, so tests import it.
import { skipTarget } from "../readers/audio-playback.js"

/** Seconds one jump moves, back or forward. */
export const JUMP = 10
/** The speeds the speed chip steps through, the iPhone's video list. */
export const SPEEDS = [0.5, 1, 1.25, 1.5, 2]
/** A slide across the whole video moves this many seconds (capped to the clip). */
export const SEEK_SPAN = 90
/** Pixels a finger moves before its direction counts (the iPhone viewer's axis lock). */
export const LOCK = 10
/** Rule 2: how long a finger holds still before a slide seeks. */
export const HOLD_MS = 300
/** The browser's own controls take this strip at the bottom of a video that has them: a touch there is theirs. */
export const CONTROLS_STRIP = 48

/** The next speed after `rate`, back to 0.5× after 2×; a speed off the list goes to the next one above it. */
export const nextSpeed = rate => SPEEDS.find(s => s > rate + 0.001) ?? SPEEDS[0]
/** "1×", "0.5×", "1.25×". */
export const speedLabel = rate => `${Math.round(rate * 100) / 100}×`

/** A stream with no end (live, or an HLS edge) gets no speed, jumps or seek. */
export const isLiveVideo = el => !!el && el.duration === Infinity

/** Where a jump of `by` seconds lands. */
export const jumpTarget = (time, by, duration) => skipTarget(time, by, duration)

/** Seconds a slide of `dx` px across a video `width` px wide moves, whole seconds. */
export const seekOffset = (dx, width) => (width > 0 ? Math.round((dx / width) * SEEK_SPAN) : 0)

/** "1:03", "1:02:03". */
export function clock(seconds) {
  const s = Math.max(0, Math.floor(Number.isFinite(seconds) ? seconds : 0))
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = String(s % 60).padStart(2, "0")
  return h ? `${h}:${String(m).padStart(2, "0")}:${r}` : `${m}:${r}`
}
/** "+0:12", "−0:05". */
export const signedClock = seconds => `${seconds < 0 ? "−" : "+"}${clock(Math.abs(seconds))}`

/** A touch on a video: `mode` "swipe" (rule 1) or "hold" (rule 2), where it started and when, and what it decided.
 *  phase: "wait" (not decided), "armed" (rule 2: held still long enough; the next slide seeks), "seek", "off" (not a
 *  seek: a scroll, a page, a tap). */
export const startTouch = (mode, x, y, t, from = 0) => ({ mode, x0: x, y0: y, t0: t, from, dx: 0, phase: "wait" })

/** The touch after the finger moved to (x, y) at time t. */
export function moveTouch(s, x, y, t) {
  if (s.phase === "off") return s
  const dx = x - s.x0, dy = y - s.y0, far = Math.max(Math.abs(dx), Math.abs(dy)) > LOCK
  if (s.phase === "seek") return { ...s, dx }
  if (s.phase === "armed") return far || dx ? { ...s, dx, phase: "seek" } : s
  // Still deciding.
  if (s.mode === "hold") {
    if (t - s.t0 >= HOLD_MS && !far) return { ...s, phase: "armed" } // it held still, then moved: a seek from here
    return far ? { ...s, phase: "off" } : s // moved before the hold: the page (or the scroll) has it
  }
  if (!far) return s
  return Math.abs(dx) > Math.abs(dy) ? { ...s, dx, phase: "seek" } : { ...s, phase: "off" }
}

/** Rule 2's timer firing at time t: a finger still down and still near where it started is armed. */
export const holdTouch = (s, t) => (s.mode === "hold" && s.phase === "wait" && t - s.t0 >= HOLD_MS ? { ...s, phase: "armed" } : s)

/** Where a seeking touch would land on a video `width` px wide, and the offset to show; null when it isn't seeking. */
export function touchTarget(s, width, duration) {
  if (s.phase !== "seek" && s.phase !== "armed") return null
  const to = skipTarget(s.from, seekOffset(s.dx, width), duration)
  return { to, offset: to - s.from }
}

/** A key while a video is on screen: "back" / "forward" (J / L), "toggle" (K, or space when nothing that takes space
 *  has focus), or null. ← and → stay on paging. */
export function keyAction(e) {
  if (e.metaKey || e.ctrlKey || e.altKey) return null
  const tag = e.target?.tagName
  if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || e.target?.isContentEditable) return null
  const k = (e.key || "").toLowerCase()
  if (k === "j") return "back"
  if (k === "l") return "forward"
  if (k === "k") return "toggle"
  if (k === " " && tag !== "BUTTON" && tag !== "A" && tag !== "VIDEO") return "toggle"
  return null
}

/** Whether a touch at clientY starts in the browser's own controls strip of `el` (a video with controls). */
export const inControlsStrip = (el, y) => {
  if (!el?.controls || typeof el.getBoundingClientRect !== "function") return false
  const r = el.getBoundingClientRect()
  return y > r.bottom - CONTROLS_STRIP
}
