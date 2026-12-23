// The place of one photo, GIF or video in a post: its height is decided on the first draw and never changes while it is
// on screen (Logen 2026-12-22, as Apple's HeldMediaShapes). Its size is the one this browser saw last time, else the one
// the post says; with neither, a 4:3 box with the whole picture fitted inside. Loading, loaded, failed and tap to load
// all sit in that box. What is learned from the file is for the next time the row is drawn fresh.
import { useLayoutEffect, useRef, useState } from "preact/hooks"
import { isShape, mediaShapes } from "../net/media-shapes.js"

if (import.meta.env) import("../styles/held-media.css")

export const UNKNOWN = { width: 4, height: 3 }
const SMALL = 100 // px: a post saying its photo is shorter than this isn't believed: 24x16 drew a full photo as a speck

// Back draws the Feed again. A box that was on screen when a tap left it comes back as it was, once, so nothing the
// reader sees moves; the rows out of sight take their own shape.
const inFeed = () => /^#\/?(feed)?(\?|$)/.test(globalThis.location?.hash ?? "")
export const fromLeft = url => inFeed() ? mediaShapes.takeBox(url) : null
/** Leaving the Feed: keeps `box` when `el` is on screen. */
export function keepLeft(url, box, el) {
  if (inFeed() || !el?.closest?.("main")?.querySelector(".feed-head")) return
  const r = el.getBoundingClientRect()
  if (r.height > 0 && r.bottom > 0 && r.top < innerHeight) mediaShapes.keepBox(url, box)
}

/** The box for `url`: { width, height, known, tallest? }. `said`: { width, height } from the post. `photo`: never drawn
 *  taller than it is (a video fills the width). */
export function heldShape(url, said, { photo = false, shapes = mediaShapes } = {}) {
  const saved = shapes.get(url)
  const s = saved ?? (isShape(said?.width, said?.height) && !(photo && said.height < SMALL) ? said : null)
  if (!s) return { ...UNKNOWN, known: false }
  return { width: s.width, height: s.height, known: true, ...(photo ? { tallest: s.height } : {}) }
}

/** `url`: what the size is kept under. `cls`: "one" (under the text), "text" (in it), "parent" (a reply's preview); each
 *  has its height limit in held-media.css. `photo`: heldShape. `own`: every photo or video drawn inside is `url` itself
 *  (a blob: of it), else only one whose src is `url`: a thumb or a still has another size. */
export function HeldMedia({ url, said, cls, photo = false, own = false, children }) {
  const [box] = useState(() => fromLeft(url) ?? heldShape(url, said, { photo }))
  const ref = useRef(null)
  useLayoutEffect(() => () => keepLeft(url, box, ref.current), [])
  const seen = e => {
    const el = e.target
    if (!own && el.getAttribute?.("src") !== url) return
    if (el.tagName === "IMG") mediaShapes.set(url, el.naturalWidth, el.naturalHeight)
    else if (el.tagName === "VIDEO") mediaShapes.set(url, el.videoWidth, el.videoHeight)
  }
  const style = { aspectRatio: `${box.width} / ${box.height}`, ...(box.tallest ? { "--tallest": `${box.tallest}px` } : {}) }
  return <span ref={ref} class={`held-media ${cls}${box.known ? "" : " unknown"}`} style={style} onLoadCapture={seen} onLoadedMetadataCapture={seen}>{children}</span>
}
