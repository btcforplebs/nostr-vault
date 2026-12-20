// A GIF as whole frames, for the meme editor: every frame drawn over the ones before it (disposal honoured), as RGBA,
// with its own delay. Pure JS, so it runs the same in every browser (Safari has no ImageDecoder for GIFs everywhere)
// and in the node tests. Caps keep a huge GIF from eating the tab: past MAX_FRAMES or MAX_PIXELS it throws TooBig.

export const MAX_FRAMES = 300
/** Width × height × frames we are willing to hold as RGBA (~160 MB): an iPhone Safari tab also holds the export's
 *  frames on top of this (Tron #3972). */
export const MAX_PIXELS = 40_000_000
/** Browsers play a 0 or 1 cs delay at 100 ms; so do we, so the timing matches what people saw. */
export const MIN_DELAY_MS = 20
const SLOW_DELAY_MS = 100

export class TooBig extends Error {}
const bad = () => new Error("not a whole GIF")

/** -> { width, height, frames: [{ rgba: Uint8ClampedArray, delay (ms) }], loop }. Throws on a broken GIF. */
export function decodeGif(bytes) {
  const b = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes)
  const sig = String.fromCharCode(...b.subarray(0, 6))
  if (sig !== "GIF87a" && sig !== "GIF89a") throw bad()
  if (b.length < 13) throw bad()
  const width = b[6] | (b[7] << 8), height = b[8] | (b[9] << 8)
  if (!width || !height) throw bad()
  if (width * height > MAX_PIXELS) throw new TooBig("That GIF is too big to write on.") // before the screen is allocated
  let i = 13
  let global = null
  if (b[10] & 0x80) { const n = 1 << ((b[10] & 7) + 1); global = b.subarray(i, i + 3 * n); i += 3 * n }
  const frames = []
  const canvas = new Uint8ClampedArray(width * height * 4) // what the screen shows now
  let gce = null, loop = 0
  const sub = at => { // concatenated sub-block data from `at`, -> { data, end }
    const parts = []; let len = 0
    for (;;) {
      if (at >= b.length) throw bad()
      const n = b[at++]
      if (!n) break
      if (at + n > b.length) throw bad()
      parts.push(b.subarray(at, at + n)); len += n; at += n
    }
    const data = new Uint8Array(len); let o = 0
    for (const p of parts) { data.set(p, o); o += p.length }
    return { data, end: at }
  }
  for (;;) {
    if (i >= b.length) break // a GIF cut short keeps the frames it has
    const kind = b[i]
    if (kind === 0x3b) break
    if (kind === 0x21) {
      const label = b[i + 1]
      const { data, end } = sub(i + 2)
      if (label === 0xf9 && data.length >= 4) {
        gce = { disposal: (data[0] >> 2) & 7, transparent: data[0] & 1 ? data[3] : -1, delay: (data[1] | (data[2] << 8)) * 10 }
      } else if (label === 0xff && data.length >= 14 && String.fromCharCode(...data.subarray(0, 11)) === "NETSCAPE2.0") {
        loop = data[12] | (data[13] << 8)
      }
      i = end
      continue
    }
    if (kind !== 0x2c) throw bad()
    if (i + 10 > b.length) throw bad()
    const fx = b[i + 1] | (b[i + 2] << 8), fy = b[i + 3] | (b[i + 4] << 8)
    const fw = b[i + 5] | (b[i + 6] << 8), fh = b[i + 7] | (b[i + 8] << 8)
    const flags = b[i + 9]
    i += 10
    let table = global
    if (flags & 0x80) { const n = 1 << ((flags & 7) + 1); table = b.subarray(i, i + 3 * n); i += 3 * n }
    const minCode = b[i++]
    // 2..8 is all a 256-colour GIF can use; a larger one would make lzw() build a table of up to 2^255 (Tron #3972).
    if (minCode < 2 || minCode > 8) throw bad()
    // A frame reaching past the screen would size its index buffer from the frame, not the screen (Tron #3972).
    if (fx + fw > width || fy + fh > height) throw bad()
    const { data, end } = sub(i)
    i = end
    if (frames.length >= MAX_FRAMES || width * height * (frames.length + 1) > MAX_PIXELS) throw new TooBig("That GIF is too big to write on.")
    const g = gce ?? { disposal: 0, transparent: -1, delay: 0 }
    gce = null
    const keep = g.disposal === 3 ? canvas.slice() : null
    const pixels = lzw(minCode, data, fw * fh)
    const rows = flags & 0x40 ? interlaced(fh) : null
    if (table) {
      for (let r = 0; r < fh; r++) {
        const y = fy + (rows ? rows[r] : r)
        if (y >= height) continue
        for (let c = 0; c < fw; c++) {
          const x = fx + c
          if (x >= width) continue
          const k = pixels[r * fw + c]
          if (k === g.transparent || 3 * k + 2 >= table.length) continue
          const o = (y * width + x) * 4
          canvas[o] = table[3 * k]; canvas[o + 1] = table[3 * k + 1]; canvas[o + 2] = table[3 * k + 2]; canvas[o + 3] = 255
        }
      }
    }
    const delay = g.delay < MIN_DELAY_MS ? SLOW_DELAY_MS : g.delay
    frames.push({ rgba: canvas.slice(), delay })
    if (g.disposal === 2) { // back to background (transparent, as browsers do) inside the frame's rectangle
      for (let y = fy; y < Math.min(height, fy + fh); y++) canvas.fill(0, (y * width + fx) * 4, (y * width + Math.min(width, fx + fw)) * 4)
    } else if (keep) canvas.set(keep)
  }
  if (!frames.length) throw bad()
  return { width, height, frames, loop }
}

/** Row order of an interlaced frame: rows[i] = the real row of the i-th row stored. */
function interlaced(h) {
  const rows = []
  for (const [start, step] of [[0, 8], [4, 8], [2, 4], [1, 2]]) for (let y = start; y < h; y += step) rows.push(y)
  return rows
}

/** GIF LZW: -> `count` colour indexes (missing ones are 0). */
export function lzw(minCode, data, count) {
  const out = new Uint8Array(count)
  const clear = 1 << minCode, eoi = clear + 1
  const prefix = new Int16Array(4096), suffix = new Uint8Array(4096), first = new Uint8Array(4096)
  const stack = new Uint8Array(4097)
  for (let k = 0; k < clear; k++) { prefix[k] = -1; suffix[k] = k; first[k] = k }
  let size = minCode + 1, mask = (1 << size) - 1, next = eoi + 1, old = -1
  let bits = 0, acc = 0, o = 0, p = 0
  while (o < count) {
    while (bits < size) { if (p >= data.length) return out; acc |= data[p++] << bits; bits += 8 }
    let code = acc & mask
    acc >>>= size; bits -= size
    if (code === clear) { size = minCode + 1; mask = (1 << size) - 1; next = eoi + 1; old = -1; continue }
    if (code === eoi) break
    if (old === -1) { if (code >= clear) return out; out[o++] = code; old = code; continue }
    let in_ = code, sp = 0
    if (code >= next) { // KwKwK
      if (code > next) return out
      stack[sp++] = first[old]; code = old
    }
    while (code >= clear) { stack[sp++] = suffix[code]; code = prefix[code] }
    stack[sp++] = code
    if (next < 4096) {
      prefix[next] = old; suffix[next] = code; first[next] = first[old]; next++
      if (next > mask && size < 12) { size++; mask = (1 << size) - 1 }
    }
    while (sp && o < count) out[o++] = stack[--sp]
    old = in_
  }
  return out
}
