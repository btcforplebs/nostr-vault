// The size of every photo and video a post has drawn, so its row has its final height from the first draw next time
// (components/HeldMedia.jsx). Apple's twin: MediaShapes.swift, MediaShapeStore.swift. Kept in this browser only, newest
// MAX, each link as a short hash; sign-out clears it for good, a save still waiting included (haven/vault.js).
import { SESSION_KEY, loadSession } from "../session.js"

export const SHAPES_KEY = "nv-post-shapes" // not "nv-media-shapes": that is the Media grid's (media-mosaic.js)
/** Width / height, from a very long screenshot to a wide banner (Apple's SavedMediaShapes.shapes). A size outside it
 *  counts as unknown: a post saying 100000x1 made a box with no height, and its picture was never seen. */
export const SHAPES = { min: 0.05, max: 10 }
const MAX = 5000
const MAX_LEFT = 100 // a few screenfuls
const SAVE_MS = 2000 // a screenful of pictures is one write

export const isShape = (w, h) => w > 0 && h > 0 && Number.isFinite(w) && Number.isFinite(h) && w / h >= SHAPES.min && w / h <= SHAPES.max

/** 64 bits of the link, as text: enough to know it again, and not the link itself. */
export function shapeKey(url) {
  let a = 0xdeadbeef, b = 0x41c6ce57
  for (let i = 0; i < url.length; i++) {
    const c = url.charCodeAt(i)
    a = Math.imul(a ^ c, 2654435761); b = Math.imul(b ^ c, 1597334677)
  }
  a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909)
  b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909)
  return (b >>> 0).toString(36) + "-" + (a >>> 0).toString(36)
}

/** "key 1200x800" a line, oldest first. A line that isn't one is skipped. */
export function readShapes(text) {
  const out = new Map()
  for (const l of String(text ?? "").split("\n").slice(-MAX)) {
    const m = /^([0-9a-z]+-[0-9a-z]+) (\d+)x(\d+)$/.exec(l)
    if (m && isShape(+m[2], +m[3])) out.set(m[1], { width: +m[2], height: +m[3] })
  }
  return out
}

/** `storage()`: localStorage, or null; `who()`: the account signed in now, or undefined (a guest's aren't saved). */
export function shapeStore({ storage = () => globalThis.localStorage, who = () => loadSession(storage())?.pubkey, saveMs = SAVE_MS } = {}) {
  let known = null, fresh = new Map(), timer = 0, owner, stopped = false
  const left = new Map() // url -> the box it was in when a tap left the Feed; never saved
  const disk = () => { try { return readShapes(storage()?.getItem(SHAPES_KEY)) } catch { return new Map() } }
  const now = () => { try { return storage() ? who() : undefined } catch { return undefined } }
  const write = () => {
    timer = 0
    // Signed out, or in as someone else, since these were seen (here or in another tab): they are not written back.
    if (stopped || !owner || now() !== owner) return
    const all = disk() // another tab may have saved its own
    for (const [k, v] of fresh) { all.delete(k); all.set(k, v) }
    fresh = new Map()
    try { storage().setItem(SHAPES_KEY, [...all].slice(-MAX).map(([k, v]) => `${k} ${v.width}x${v.height}`).join("\n")) } catch {} // full: they are only a cache
  }
  const forget = () => { clearTimeout(timer); timer = 0; known = new Map(); fresh = new Map(); left.clear() }
  return {
    /** -> { width, height }, or null when this browser hasn't drawn it. */
    get(url) { return (known ??= disk()).get(shapeKey(url)) ?? null },
    set(url, width, height) {
      if (stopped || !isShape(width, height)) return
      known ??= disk()
      const k = shapeKey(url), had = known.get(k), v = { width: Math.max(1, Math.round(width)), height: Math.max(1, Math.round(height)) }
      if (had?.width === v.width && had.height === v.height) return
      known.delete(k); known.set(k, v)
      if (known.size > MAX) known.delete(known.keys().next().value)
      const me = now()
      if (!me) return
      if (owner !== me) { owner = me; fresh = new Map() }
      fresh.set(k, v)
      timer ||= setTimeout(write, saveMs)
    },
    /** The box `url` was in, for Back: kept until it is taken, once. */
    keepBox(url, box) {
      if (stopped) return
      left.delete(url); left.set(url, box)
      if (left.size > MAX_LEFT) left.delete(left.keys().next().value)
    },
    takeBox(url) { const b = left.get(url) ?? null; left.delete(url); return b },
    /** Forgets every shape. `stop`: and keeps none seen after this, until the page is loaded again (sign-out: pictures
     *  still loading behind it must not bring any back). */
    clear({ stop = false, from = storage() } = {}) {
      forget()
      stopped ||= stop
      try { from?.removeItem(SHAPES_KEY) } catch {}
    },
    /** Another tab changed `key` (null: all of it): signed out or in as someone else there, or forgot the shapes. */
    changed({ key, newValue = null }) {
      if (key === null || (key === SHAPES_KEY && newValue === null)) forget()
      if ((key === null || key === SESSION_KEY) && owner && now() !== owner) { forget(); stopped = true }
    },
  }
}

export const mediaShapes = shapeStore()
if (globalThis.localStorage) globalThis.addEventListener?.("storage", e => mediaShapes.changed(e))
