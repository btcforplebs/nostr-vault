// A post opening in place in the Feed, and the one it closes, grow and shrink instead of swapping (Logen 2026-12-22:
// media and text morph into their opened size and place during the tap, on the same spring). The redraw puts the final
// layout in at once; from the first frame each part is drawn where, and as big as, it was in the old look, and travels to
// its own place: transforms, so nothing inside is laid out again. The room the post takes goes the same way.
import { move } from "./motion.js"

/** Part of a post -> where it is in a line (CondensedNote) and in the open post (NoteCard). */
const PARTS = {
  face: ".condensed-avatar, .note-head > .avatar-menu",
  name: ".condensed-name .author-name, .note-head .author-link .author-name",
  text: ".condensed-text, .thread-open .note-text",
  media: ".condensed-pic, .thread-open .media-box > *",
}
const MORPH = "post-sizes" // one object: a new tap takes over from the sizes on screen
const extra = new WeakMap() // post -> px of room it has now beyond its own height (below 0: less), while it moves

const partsOf = el => Object.entries(PARTS).map(([name, sel]) => [name, el.querySelector(sel)]).filter(([, p]) => p)
const fontSize = el => parseFloat(getComputedStyle(el).fontSize) || 1

/** How `el` (a line or the open post) looks now: its top, the height it takes, and its parts. null for none. */
export function postLook(el) {
  if (!el) return null
  const box = el.getBoundingClientRect(), parts = {}
  for (const [name, p] of partsOf(el)) {
    const r = p.getBoundingClientRect()
    // A part of a post still moving is drawn scaled: its text is that much smaller or bigger than its font says.
    const drawn = p.offsetWidth ? r.width / p.offsetWidth : 1
    parts[name] = { x: r.left - box.left, y: r.top - box.top, w: r.width, h: r.height, font: fontSize(p) * drawn, img: p.querySelector?.("img")?.currentSrc || "" }
  }
  return { top: box.top, height: box.height + (extra.get(el) ?? 0), parts }
}

/** How far one part is from its `old` look: { dx, dy, scale } to be drawn as it was, or null when it is the same. */
export function partGap(name, old, now) {
  if (!old || !now.w || !now.h || !old.w || !old.h) return null
  // Text wraps differently in its new width, so it goes by its size; a photo and a face by their width.
  const scale = name === "text" || name === "name" ? old.font / now.font : old.w / now.w
  const dx = old.x - now.x, dy = old.y - now.y
  return Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5 && Math.abs(scale - 1) < 0.01 ? null : { dx, dy, scale }
}

/** The part's transform with `left` of the way to go. `inside`: { gap, x, y }, the moving part it is drawn in (a photo
 *  in its post's text) and its place in there: that part's own move is taken back out, so the two don't add up. */
export function partAt({ dx, dy, scale }, left, inside = null) {
  if (!left) return ""
  let x = dx * left, y = dy * left, k = 1 + (scale - 1) * left
  if (inside) {
    const s = 1 + (inside.gap.scale - 1) * left
    x = (inside.x + x - inside.gap.dx * left) / s - inside.x
    y = (inside.y + y - inside.gap.dy * left) / s - inside.y
    k /= s
  }
  return `translate(${x}px, ${y}px) scale(${k})`
}
const STILL = { dx: 0, dy: 0, scale: 1 }

/** `pairs`: [post as drawn now, its look before the redraw], each growing or shrinking into itself on one spring. */
export function morphPosts(pairs) {
  const steps = [], undo = []
  const set = (el, k, v) => { el.style[k] = v }
  for (const [el, old] of pairs) {
    if (!el || !old) continue
    const now = postLook(el), room = old.height - now.height, own = parseFloat(getComputedStyle(el).marginBottom) || 0
    // Room taken away by a margin, not a set height, so a photo landing meanwhile still gets its own.
    steps.push(left => {
      const px = room * left
      extra.set(el, px)
      set(el, "marginBottom", `${own + px}px`)
      set(el, "clipPath", `inset(0 -100vw ${-px}px -100vw)`)
    })
    undo.push(() => { extra.delete(el); set(el, "marginBottom", ""); set(el, "clipPath", "") })
    const parts = Object.fromEntries(partsOf(el)), textGap = parts.text ? partGap("text", old.parts.text, now.parts.text) : null
    for (const [name, p] of Object.entries(parts)) {
      const inside = name === "media" && textGap && parts.text.contains(p)
        ? { gap: textGap, x: now.parts.media.x - now.parts.text.x, y: now.parts.media.y - now.parts.text.y } : null
      const gap = partGap(name, old.parts[name], now.parts[name]) ?? (inside && STILL)
      if (!gap) continue
      set(p, "transformOrigin", "0 0")
      // The photo on screen stays there, growing, until its full copy has loaded over it.
      const under = name === "media" && old.parts.media?.img
      if (under) set(p, "background", `center / contain no-repeat url(${JSON.stringify(under)})`)
      steps.push(left => set(p, "transform", partAt(gap, left, inside)))
      undo.push(() => {
        set(p, "transform", ""); set(p, "transformOrigin", "")
        if (!under) return
        const img = p.querySelector("img"), clear = () => set(p, "background", "")
        if (!img || img.complete) clear()
        else { img.addEventListener("load", clear, { once: true }); img.addEventListener("error", clear, { once: true }) }
      })
    }
    // What the line didn't have (the action bar) comes up as the post opens.
    const bar = el.querySelector(".note-actions")
    if (bar) { steps.push(left => set(bar, "opacity", String(1 - Math.max(0, left)))); undo.push(() => set(bar, "opacity", "")) }
  }
  if (!steps.length) return () => {}
  return move(MORPH, left => steps.forEach(f => f(left)), { onEnd: () => undo.forEach(f => f()) })
}
