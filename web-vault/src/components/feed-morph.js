// A post opening in place in the Feed, and the one it closes, as one move with the scroll to the tap line, like the
// iPhone app (Logen 2026-12-23): the words are in their place at once, the card opens downward, the picture fades in
// where it belongs and never crosses the words. Closing is the same in reverse.
// The redraw puts the final layout in, and the page scrolls once, to where it ends. Then every card and line is drawn
// where it was and slides home: transforms and clips only, worked out before the first frame. Nothing is measured, laid
// out or scrolled on the way: iPhone Safari reports a scroll late, so a scroll per frame chased itself past the line.
import { move, scrollObject, scrollPos, scrollTo, stopMove } from "./motion.js"

export const SIZES = "post-sizes" // the rest of a move whose travel the reader's finger stopped
const FAR = 400 // px outside the view: nothing there needs to move
const STUCK = ".feed-head, .new-posts, .tap-room, [data-tap-ghost]" // held by the page, or not part of the list
const more = new WeakMap() // element -> px it shows beyond its own height now (below 0: clipped), while it moves

/** Everything in `node` that moves as one piece: its children, and the children of each one holding a changed post. */
function pieces(node, changed, out = [], parent = null) {
  for (const el of node.children) {
    if (el.matches(STUCK)) continue
    out.push([el, parent])
    if (changed.some(c => c !== el && el.contains(c))) pieces(el, changed, out, el)
  }
  return out
}
const lookOf = el => { const r = el.getBoundingClientRect(); return { top: r.top, height: r.height + (more.get(el) ?? 0) } }

/** How the list looks now, read before the redraw. `line`: the tapped line; `open`: the post open until now, or null. */
export function feedLook(line, open = null) {
  const main = (line ?? open)?.closest("main")
  if (!main) return null
  const tops = new Map(pieces(main, [line, open].filter(Boolean)).map(([el]) => [el, lookOf(el)]))
  return { tops, line: line && lookOf(line), open: open && { ...lookOf(open), el: open, width: open.offsetWidth } }
}

const px = v => Math.round(v * 100) / 100
const roundness = el => getComputedStyle(el).borderBottomLeftRadius || "0px"

/** The closed post's picture and buttons, over the line it became: they fade where they were as the card closes up. */
function closing(line, open) {
  const g = open.el
  if (g.isConnected) return null
  for (const el of [g, ...g.querySelectorAll("[data-note-id], [data-tap-open]")]) { el.removeAttribute("data-note-id"); el.removeAttribute("data-tap-open") }
  g.setAttribute("data-tap-ghost", ""); g.setAttribute("aria-hidden", "true"); g.inert = true
  line.append(g)
  return g
}
/** The rest of a card that gets shorter, behind it, until the cards under it have slid up. */
function backing(card, height) {
  const b = document.createElement("i")
  b.setAttribute("data-tap-ghost", "back"); b.setAttribute("aria-hidden", "true")
  b.style.height = `${height}px`
  card.append(b)
  return b
}

/**
 * Moves the list from `look` (feedLook) to how it is now, `el` being the opened post and `line` the closed one's line,
 * and scrolls `pane` (null: the page) so `el` lands at window y `to`. The reader's finger stops the travel where it
 * is; the sizes finish.
 */
export function feedMove(look, { el, line = null, pane = null, to }) {
  const object = scrollObject(pane), main = el.closest("main")
  stopMove(object); stopMove(SIZES)
  // Once, before the first frame: where the page ends up. Every place below is read after it.
  const y0 = scrollPos(object), top0 = el.getBoundingClientRect().top
  scrollTo(object, y0 + top0 - to)
  const all = pieces(main, [el, line].filter(Boolean)), dy = new Map(), steps = [], undo = [], view = globalThis.innerHeight ?? 0
  const set = (e, k, v) => { e.style[k] = v }
  const rects = all.map(([e]) => e.getBoundingClientRect())
  let travel = 0
  all.forEach(([e, parent], i) => {
    const now = rects[i], old = e === el ? look.line : e === line ? look.open : look.tops.get(e), up = parent ? dy.get(parent) ?? 0 : 0
    const by = old ? old.top - now.top : up
    dy.set(e, by)
    if (e === el) travel = by
    const far = r => r.top > view + FAR || r.top + r.height < -FAR
    if (!old || (far(old) && far(now))) return
    const grown = now.height - old.height, card = e.classList.contains("thread-card")
    const piece = { dy: by - up, cut: card || e === el ? grown : 0, root: !parent }
    if (Math.abs(piece.dy) >= 0.5 || (grown < -0.5 && card)) {
      set(e, "willChange", "transform")
      steps.push((left, stopped) => set(e, "transform", `translate3d(0, ${px((piece.dy - (piece.root ? stopped : 0)) * left)}px, 0)`))
      undo.push(() => { set(e, "transform", ""); set(e, "willChange", "") })
    }
    if (piece.cut > 0.5) {
      const round = card ? ` round ${roundness(e)}` : ""
      steps.push(left => { more.set(e, -piece.cut * left); set(e, "clipPath", `inset(0 0 ${px(piece.cut * left)}px${round})`) })
      undo.push(() => { more.delete(e); set(e, "clipPath", "") })
    }
    if (card && grown < -0.5) {
      const b = backing(e, old.height), round = roundness(e)
      steps.push(left => { more.set(e, -grown * left); set(b, "clipPath", `inset(0 0 ${px(-grown * (1 - left))}px round ${round})`) })
      undo.push(() => { more.delete(e); b.remove() })
    }
    if (e === line && look.open) {
      const g = closing(e, look.open), shrunk = Math.max(0, look.open.height - now.height)
      if (!g) return
      set(g, "width", `${look.open.width}px`)
      steps.push(left => { more.set(e, shrunk * left); set(g, "opacity", String(px(left))); set(g, "clipPath", `inset(0 0 ${px(shrunk * (1 - left))}px)`) })
      undo.push(() => { more.delete(e); g.remove() })
    }
  })
  const picture = el.querySelector(".media-box")
  if (picture) { steps.push(left => set(picture, "opacity", String(px(1 - left)))); undo.push(() => set(picture, "opacity", "")) }

  let at = 1, stopped = 0
  const draw = left => { at = Math.max(0, left); for (const s of steps) s(at, stopped) } // the spring's last hair past the end is no move at all
  // What lands above the post on the way (new posts, a picture) moves it in the page: the page follows, once each time.
  const place = () => el.getBoundingClientRect().top - travel * at + scrollPos(object)
  const y1 = scrollPos(object), was = rects[all.findIndex(([e]) => e === el)].top + y1
  const grows = globalThis.ResizeObserver && el.parentElement !== main ? new ResizeObserver(() => { const d = place() - was; if (el.isConnected && Math.abs(d) >= 1) scrollTo(object, y1 + d) }) : null
  const clear = () => undo.forEach(f => f())
  move(object, draw, {
    finger: true,
    onEnd: finished => {
      grows?.disconnect()
      if (finished || !el.isConnected) return clear()
      // Stopped: the page takes over the travel so far, and the sizes go on around the post, which stays where it is.
      const rest = at
      scrollTo(object, scrollPos(object) - travel * rest)
      stopped = travel
      move(SIZES, left => draw(rest * left), { onEnd: clear })
    },
  })
  grows?.observe(main)
}
