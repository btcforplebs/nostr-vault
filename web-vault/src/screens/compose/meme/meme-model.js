// A meme's text boxes, as the iPhone's MemeTextBox.swift: every measure is a fraction of the picture (centre across
// and down, wrap width and font size as parts of its width), so a box sits in the same place in the editor and in
// the exported file. v2 adds `from` / `to`: the part of a GIF a box shows in, as fractions of its whole run (0..1).

export const MIN_WIDTH = 0.2, MAX_WIDTH = 1
export const MIN_FONT = 0.03, MAX_FONT = 0.3
/** Below this the editor won't let a show range shrink: about a tenth of the GIF. */
export const MIN_SPAN = 0.05

const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v))
let seq = 0
export const newBox = (cx, cy) => ({ id: ++seq, text: "", cx, cy, width: 0.9, size: 0.1, from: 0, to: 1 })

/** The boxes a fresh template starts with: top, bottom, and a middle one for templates made for three or more. */
export function startingBoxes(count) {
  if (count <= 1) return [newBox(0.5, 0.12)]
  if (count === 2) return [newBox(0.5, 0.12), newBox(0.5, 0.88)]
  return [newBox(0.5, 0.12), newBox(0.5, 0.5), newBox(0.5, 0.88)]
}

export const moved = (b, cx, cy) => ({ ...b, cx: clamp(cx, 0, 1), cy: clamp(cy, 0, 1) })
/** Grown or shrunk by `factor` from `start` (the box as the gesture began), keeping the text's shape. */
export const scaled = (b, factor, start = b) => {
  const f = Math.max(0.1, factor)
  return { ...b, width: clamp(start.width * f, MIN_WIDTH, MAX_WIDTH), size: clamp(start.size * f, MIN_FONT, MAX_FONT) }
}
/** A new show range, kept in 0..1, in order, and at least MIN_SPAN long. `which`: "from" or "to". */
export function ranged(b, which, v) {
  v = clamp(v, 0, 1)
  if (which === "from") return { ...b, from: clamp(Math.min(v, b.to - MIN_SPAN), 0, 1) }
  return { ...b, to: clamp(Math.max(v, b.from + MIN_SPAN), 0, 1) }
}
/** Whether the box shows at `t` (0..1 of the GIF's run). A still always shows every box. */
export const showsAt = (b, t) => t >= b.from - 1e-9 && t <= b.to + 1e-9
export const hasText = boxes => boxes.some(b => b.text.trim())

/** Where each frame starts, as a fraction of the run: frame i shows from starts[i] to starts[i+1]. */
export function frameStarts(delays) {
  const total = delays.reduce((s, d) => s + d, 0) || 1
  const starts = []
  let at = 0
  for (const d of delays) { starts.push(at / total); at += d }
  return { starts, total }
}
/** The frame showing at `t`. */
export function frameAt(starts, t) {
  let lo = 0, hi = starts.length - 1
  while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (starts[mid] <= t) lo = mid; else hi = mid - 1 }
  return lo
}
/** A box is on frame i when its range covers the middle of that frame. */
export function boxesOnFrame(boxes, starts, i) {
  const mid = (starts[i] + (i + 1 < starts.length ? starts[i + 1] : 1)) / 2
  return boxes.filter(b => b.text.trim() && showsAt(b, mid))
}

/** "1.2 s". */
export const seconds = ms => `${(ms / 1000).toFixed(ms < 10_000 ? 1 : 0)} s`
