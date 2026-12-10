// Small pictures drawn small (perf audit 2026-11-20 L2, L3). An <img> keeps its source decoded at natural size: a
// 4000 px photo in a 40 px avatar holds ~48 MB, and 84 feed images held 754 MB for 5 MB of pixels shown. An animated
// GIF also repaints on the main thread for as long as it is on screen (3–28 % of a core each). So an avatar or a feed
// picture is fetched once, decoded off the main thread, drawn at the size it is shown (times the screen's pixel
// ratio) and kept as a small still image; an animated one plays only while hovered or focused, and the lightbox still
// opens the original. Where that can't be done (no CORS on the server, no createImageBitmap) the caller draws the
// original as before.
import { useEffect, useState } from "preact/hooks"

/** Done stills per url and size: { src, animated }; src null = draw the original. Oldest dropped past MAX. */
const done = new Map()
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

// The downloaded originals, per url, so one picture drawn at two sizes (an avatar at 40 px in the feed, 96 on the
// profile, 28 in reactions) is fetched once (runtime weight #4: 185 urls fetched twice, 8.9 MB of a 10-minute visit;
// the HTTP cache missed them: nostr.build's `Vary: Origin`, and a still evicted past MAX). Kept up to ORIGINALS_BYTES
// in all, oldest out first; one over ORIGINAL_MAX_BYTES isn't kept (a feed photo, drawn at one size). A url whose fetch
// failed (CORS, 404) isn't asked again this session: the caller draws the original itself.
const originals = new Map() // url -> Blob
const fetching = new Map() // url -> Promise<Blob>
const failed = new Set()
let originalBytes = 0
export const ORIGINALS_BYTES = 24 * 1024 * 1024
export const ORIGINAL_MAX_BYTES = 2 * 1024 * 1024
const FAILED_MAX = 2000
/** Tests: the fetch, and a clean slate. */
export const smallImageNet = { fetch: (...a) => globalThis.fetch(...a) }
export function resetSmallImages() { done.clear(); pending.clear(); originals.clear(); fetching.clear(); failed.clear(); originalBytes = 0 }

function keepOriginal(url, blob) {
  if (blob.size > ORIGINAL_MAX_BYTES) return
  originals.set(url, blob)
  originalBytes += blob.size
  while (originalBytes > ORIGINALS_BYTES && originals.size) {
    const [k, b] = originals.entries().next().value
    originals.delete(k)
    originalBytes -= b.size
  }
}

/** `url`'s bytes, fetched once per session while kept. Rejects for a failed fetch (and again, without asking, after). */
export function originalOf(url) {
  const kept = originals.get(url)
  if (kept) { originals.delete(url); originals.set(url, kept); return Promise.resolve(kept) }
  if (failed.has(url)) return Promise.reject(new Error("failed before"))
  if (!fetching.has(url)) {
    fetching.set(url, (async () => {
      const res = await smallImageNet.fetch(url, { mode: "cors", credentials: "omit", referrerPolicy: "no-referrer" })
      if (!res.ok) throw new Error(`HTTP ${res.status}`)
      const blob = await res.blob()
      keepOriginal(url, blob)
      return blob
    })().catch(err => {
      if (failed.size >= FAILED_MAX) failed.clear()
      failed.add(url)
      throw err
    }).finally(() => fetching.delete(url)))
  }
  return fetching.get(url)
}

/** -> { src, animated }: src a blob: URL of the small still, or null to draw `url` as it is. */
async function makeStill(url, box, fit) {
  if (typeof createImageBitmap !== "function" || typeof OffscreenCanvas !== "function") return { src: null, animated: false }
  const blob = await originalOf(url)
  const animated = animatedBytes(blob.type, new Uint8Array(await blob.slice(0, 256).arrayBuffer()))
  const bmp = await createImageBitmap(blob)
  try {
    const s = scaleFor(bmp.width, bmp.height, box, fit)
    if (s >= 1 && !animated) return { src: null, animated }
    const w = Math.max(1, Math.round(bmp.width * s)), h = Math.max(1, Math.round(bmp.height * s))
    const c = new OffscreenCanvas(w, h)
    const g = c.getContext("2d")
    g.imageSmoothingQuality = "high"
    g.drawImage(bmp, 0, 0, w, h)
    const out = await c.convertToBlob({ type: "image/webp", quality: 0.85 })
    return { src: URL.createObjectURL(out), animated }
  } finally { bmp.close() }
}

function remember(key, v) {
  done.set(key, v)
  while (done.size > MAX) {
    const [k, old] = done.entries().next().value
    done.delete(k)
    if (old.src) URL.revokeObjectURL(old.src)
  }
}

/** The still for `url` in a box (CSS px; the pixel ratio is applied here) -> promise of { src, animated }. A failed
 *  fetch (CORS, 404) is { src: null }: the caller draws the original, which keeps its own error and mesh handling. */
export function stillOf(url, box, fit) {
  const dpr = Math.min(3, Math.max(1, globalThis.devicePixelRatio || 1))
  const px = { w: Math.ceil(box.w * dpr), h: Math.ceil(box.h * dpr) }
  const key = `${fit}|${px.w}x${px.h}|${url}`
  if (done.has(key)) { const v = done.get(key); done.delete(key); done.set(key, v); return Promise.resolve(v) }
  if (!pending.has(key)) {
    pending.set(key, makeStill(url, px, fit).catch(() => ({ src: null, animated: false }))
      .then(v => { pending.delete(key); remember(key, v); return v }))
  }
  return pending.get(key)
}

const httpUrl = u => typeof u === "string" && /^https:\/\//i.test(u)

/**
 * What an <img> for `url` should show. `box`: { w, h } in CSS px, or a function of the element (measured on first
 * sight); `fit`: "cover" | "contain"; `near`: false holds the fetch until it is (lazy, as loading="lazy").
 * -> { src, ready, animated, hover: { onPointerEnter, onPointerLeave, onFocus, onBlur }, ref }
 * `ready` false: nothing decided yet (draw a blank of the same size, not the original). An animated picture shows
 * its original while hovered or focused.
 */
export function useSmallSrc(url, { box, fit = "cover", lazy = true } = {}) {
  const ok = httpUrl(url)
  const [got, setGot] = useState(null) // { url, src, animated }
  const [live, setLive] = useState(false)
  // The node itself, not a ref read once: Preact can put a new node under the same component (the row redrawn), and
  // an observer left on the old, detached one never fires, so the face stayed on its grey placeholder for good
  // (Logen's Notifications 2026-11-20: 37-79 faces). A callback ref re-runs the effect for each node it gets.
  const [el, ref] = useState(null)
  const has = got?.url === url
  useEffect(() => {
    if (!ok || has) return
    let gone = false, io = null
    const go = () => {
      const b = typeof box === "function" ? box(el) : box
      if (!b?.w || !b?.h) { setGot({ url, src: null, animated: false }); return }
      stillOf(url, b, fit).then(v => { if (!gone) setGot({ url, ...v }) })
    }
    if (!lazy || typeof IntersectionObserver !== "function") go()
    else if (el) {
      io = new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) { io.disconnect(); io = null; go() } }, { rootMargin: "800px" })
      io.observe(el)
    }
    return () => { gone = true; io?.disconnect() }
  }, [url, ok, el, has])
  const mine = got?.url === url ? got : null
  const on = () => setLive(true), off = () => setLive(false)
  const hover = mine?.animated ? { onPointerEnter: on, onPointerLeave: off, onFocus: on, onBlur: off } : {}
  if (!ok) return { src: url, ready: true, animated: false, hover, ref }
  if (!mine) return { src: null, ready: false, animated: false, hover, ref }
  return { src: mine.src && !(mine.animated && live) ? mine.src : url, ready: true, animated: mine.animated, hover, ref }
}
