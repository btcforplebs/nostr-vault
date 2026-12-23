// Small pictures drawn small (perf audit 2026-11-20 L2, L3). An <img> keeps its source decoded at natural size: a
// 4000 px photo in a 40 px avatar holds ~48 MB, and 84 feed images held 754 MB for 5 MB of pixels shown. An animated
// GIF also repaints on the main thread for as long as it is on screen (3–28 % of a core each). So an avatar or a feed
// picture is fetched once, decoded off the main thread, drawn at the size it is shown (times the screen's pixel
// ratio) and kept as a small still image; an animated one plays only while hovered or focused, and the lightbox still
// opens the original. Where that can't be done (no CORS on the server, no createImageBitmap) the caller draws the
// original as before.
import { useEffect, useState } from "preact/hooks"
import { TooBig, engineNet, loadOriginal, resetMediaEngine, want } from "../net/media-engine.js"
import { FEED_PHOTO_CAP } from "../net/media-policy.js"
import { paced } from "../net/low-data.js"
import { settled } from "./motion.js"

/** Done stills per url and size: { src, animated }; src null = draw the original. Oldest dropped past MAX. */
const done = new Map()
const best = new Map() // the same without its size -> the largest done still: { key, w, v }
const pending = new Map()
const MAX = 600

const animatedBytes = (type, b) => {
  if (type === "image/gif") return true
  const text = String.fromCharCode(...b.subarray(0, 256))
  if (type === "image/webp") return text.includes("ANIM")
  if (type === "image/png" || type === "image/apng") return text.includes("acTL")
  return false
}

/** How far a w×h picture must shrink for a box×box-sized slot: "contain" fits inside, "cover" fills it. ≤ 1. */
export function scaleFor(w, h, box, fit) {
  const s = fit === "cover" ? Math.max(box.w / w, box.h / h) : Math.min(box.w / w, box.h / h)
  return Math.min(1, s)
}

// The downloaded originals come from the media engine (net/media-engine.js): one download per url across sizes, kept
// in memory and on disk, cancelled when no view wants it, retried with backoff. A url the server won't share (no CORS)
// or that failed: the caller draws the original itself, which keeps its own error, Try again and mesh handling.
// Feed photos over PHOTO_CAP_BYTES wait for a tap (Logen ec8e012e, runtime weight #1: 21 photos over 1 MB were 59 MB,
// half of a 10-minute visit; one was 9.8 MB). A capped ask reads Content-Length before the body and stops there; with
// no length it counts the body as it comes and stops at the cap.
export { ORIGINALS_BYTES, ORIGINAL_MAX_BYTES, TooBig } from "../net/media-engine.js"
export const PHOTO_CAP_BYTES = FEED_PHOTO_CAP
/** Tests: the fetch (the engine's), and a clean slate. */
export const smallImageNet = engineNet
export function resetSmallImages() { done.clear(); best.clear(); pending.clear(); resetMediaEngine() }

/** `url`'s bytes (net/media-engine.js loadOriginal). `maxBytes`: over it, rejects with TooBig. `pri`: queue order. */
export const originalOf = (url, { maxBytes = 0, pri = 1 } = {}) => loadOriginal(url, { maxBytes, pri })

/** -> { src, animated, width?, height?, tooBig? }: src a blob: URL of the small still, or null to draw `url` as it is. `tooBig`: the
 *  original is over `maxBytes` (its size, -1 unknown): draw a tap-to-load tile, not the original. */
async function makeStill(url, box, fit, maxBytes, pri) {
  if (typeof createImageBitmap !== "function" || typeof OffscreenCanvas !== "function") return { src: null, animated: false }
  let blob
  try { blob = await originalOf(url, { maxBytes, pri }) } catch (err) {
    if (err instanceof TooBig) return { src: null, animated: false, tooBig: err.size }
    if (err?.name === "AbortError") return STOPPED
    throw err
  }
  const animated = animatedBytes(blob.type, new Uint8Array(await blob.slice(0, 256).arrayBuffer()))
  const bmp = await createImageBitmap(blob)
  try {
    const s = scaleFor(bmp.width, bmp.height, box, fit)
    const size = { width: bmp.width, height: bmp.height } // the original's
    if (s >= 1 && !animated) return { src: null, animated, ...size }
    const w = Math.max(1, Math.round(bmp.width * s)), h = Math.max(1, Math.round(bmp.height * s))
    const c = new OffscreenCanvas(w, h)
    const g = c.getContext("2d")
    g.imageSmoothingQuality = "high"
    g.drawImage(bmp, 0, 0, w, h)
    const out = await c.convertToBlob({ type: "image/webp", quality: 0.85 })
    return { src: URL.createObjectURL(out), animated, ...size }
  } finally { bmp.close() }
}

const nameOf = (url, fit, maxBytes) => `${maxBytes ? `cap${maxBytes}|` : ""}${fit}|${url}`
const pxOf = box => { const dpr = Math.min(3, Math.max(1, globalThis.devicePixelRatio || 1)); return { w: Math.ceil(box.w * dpr), h: Math.ceil(box.h * dpr) } }
/** A still already made that can be drawn now in `box`, so a face drawn again elsewhere never blinks: its own, or
 *  another size's. `rough`: that one is too small to stay (a reply line's 26 px face for a 40 px one), so its own is
 *  still asked for. Null: none yet. */
export function readyStill(url, box, fit, maxBytes = 0) {
  const b = best.get(nameOf(url, fit, maxBytes))
  return b ? { ...b.v, rough: b.w < pxOf(box).w * 0.75 } : null
}

function remember(key, v, name, w) {
  done.set(key, v)
  if (v.tooBig == null && !(best.get(name)?.w > w)) best.set(name, { key, w, v })
  while (done.size > MAX) {
    const [k, old] = done.entries().next().value
    done.delete(k)
    for (const [n, b] of best) if (b.key === k) { best.delete(n); break }
    if (old.src) URL.revokeObjectURL(old.src)
  }
}

/** A still whose download stopped because no view wanted it any more: not kept, asked again next time. */
export const STOPPED = Object.freeze({ src: null, animated: false, stopped: true })

/** The still for `url` in a box (CSS px; the pixel ratio is applied here) -> promise of { src, animated }. A failed
 *  fetch (CORS, 404) is { src: null }: the caller draws the original, which keeps its own error and mesh handling.
 *  STOPPED: every view let go before it came (net/media-engine.js want). */
export function stillOf(url, box, fit, { maxBytes = 0, pri = 1 } = {}) {
  const px = pxOf(box)
  const key = `${maxBytes ? `cap${maxBytes}|` : ""}${fit}|${px.w}x${px.h}|${url}`
  if (done.has(key)) { const v = done.get(key); done.delete(key); done.set(key, v); return Promise.resolve(v) }
  if (!pending.has(key)) {
    pending.set(key, makeStill(url, px, fit, maxBytes, pri).catch(() => ({ src: null, animated: false }))
      .then(v => { pending.delete(key); if (!v.stopped) remember(key, v, nameOf(url, fit, maxBytes), px.w); return v }))
  }
  return pending.get(key)
}

const httpUrl = u => typeof u === "string" && /^https:\/\//i.test(u)

/**
 * What an <img> for `url` should show. `box`: { w, h } in CSS px, or a function of the element (measured on first
 * sight); `fit`: "cover" | "contain"; `near`: false holds the fetch until it is (lazy, as loading="lazy").
 * -> { src, ready, animated, hover: { onPointerEnter, onPointerLeave, onFocus, onBlur }, ref }
 * `ready` false: nothing decided yet (draw a blank of the same size, not the original). An animated picture shows
 * its original while hovered or focused. `pri`: the engine's queue order (0 avatars, 1 feed, 2 grids).
 * While the picture is near the screen it is wanted (net/media-engine.js want): scrolled away or gone before it came,
 * its download stops, and it starts again if it comes back.
 */
export function useSmallSrc(url, { box, fit = "cover", lazy = true, maxBytes = 0, pri = 1 } = {}) {
  const ok = httpUrl(url)
  const [got, setGot] = useState(() => { // { url, src, animated }
    const v = ok && typeof box !== "function" ? readyStill(url, box, fit, maxBytes) : null
    return v && { url, ...v }
  })
  const [live, setLive] = useState(false)
  // The node itself, not a ref read once: Preact can put a new node under the same component (the row redrawn), and
  // an observer left on the old, detached one never fires, so the face stayed on its grey placeholder for good
  // (Logen's Notifications 2026-11-20: 37-79 faces). A callback ref re-runs the effect for each node it gets.
  const [el, ref] = useState(null)
  const has = got?.url === url && !got.rough
  useEffect(() => {
    if (!ok || has) return
    let gone = false, io = null, asked = false, drop = null
    const hold = () => { drop ??= want(url) }
    const letGo = () => { drop?.(); drop = null }
    const go = () => {
      hold()
      if (asked) return
      const b = typeof box === "function" ? box(el) : box
      if (!b?.w || !b?.h) { setGot({ url, src: null, animated: false }); return }
      asked = true
      // Not in the middle of a move: making a big photo small holds up its frames.
      new Promise(settled).then(() => (gone ? STOPPED : stillOf(url, b, fit, { maxBytes, pri }))).then(v => {
        if (gone) return
        if (v.stopped) { asked = false; if (drop) go(); return } // stopped while away; back on screen: ask again
        letGo(); io?.disconnect(); setGot({ url, ...v })
      })
    }
    if (!lazy || typeof IntersectionObserver !== "function") go()
    else if (el) {
      io = new IntersectionObserver(es => { if (es[es.length - 1].isIntersecting) go(); else letGo() }, { rootMargin: paced("800px", "200px") }) // Low data: no reading far ahead
      io.observe(el)
    }
    return () => { gone = true; io?.disconnect(); letGo() }
  }, [url, ok, el, has])
  const mine = got?.url === url ? got : null
  const on = () => setLive(true), off = () => setLive(false)
  const hover = mine?.animated ? { onPointerEnter: on, onPointerLeave: off, onFocus: on, onBlur: off } : {}
  if (!ok) return { src: url, ready: true, animated: false, hover, ref }
  if (!mine) return { src: null, ready: false, animated: false, hover, ref }
  // Over `maxBytes`: no src; the caller draws its tap-to-load tile (tooBig: the size, -1 unknown).
  if (mine.tooBig != null) return { src: null, ready: true, animated: false, tooBig: mine.tooBig, hover, ref }
  return { src: mine.src && !(mine.animated && live) ? mine.src : url, ready: true, animated: mine.animated, width: mine.width, height: mine.height, hover, ref }
}
