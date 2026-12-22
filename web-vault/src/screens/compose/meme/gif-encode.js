// An animated GIF from RGBA frames, for a GIF meme. One palette for the whole GIF (median cut over every frame, with
// pure white and black always in it, so the lettering stays clean and nothing flickers between frames), and each
// frame after the first only stores the pixels that changed (the rest are transparent over the frame before), which
// keeps a talking-head GIF small. Frame timing is kept as given (ms, stored in hundredths). Pure JS: tested in node.

const TRANSPARENT = 255 // the reserved index: "same as the frame before"
/** Squared RGB distance under which a pixel counts as unchanged (about 8 levels a channel). */
const SAME = 3 * 8 * 8
const BITS = 5, SIDE = 1 << BITS, BINS = SIDE * SIDE * SIDE
const keyOf = (r, g, b) => ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)

/** Up to `n` colours ([r, g, b] lists) that stand for the pixels' histogram, plus white and black. */
export function paletteOf(frames, n = 254) {
  const hist = new Uint32Array(BINS)
  for (const f of frames) {
    const px = f.rgba, step = px.length > 4_000_000 ? 8 : 4 // big frames are sampled every other pixel
    for (let o = 0; o < px.length; o += step) hist[keyOf(px[o], px[o + 1], px[o + 2])]++
  }
  const used = []
  for (let k = 0; k < BINS; k++) if (hist[k]) used.push(k)
  const colour = k => [((k >> 10) & 31) * 8 + 4, ((k >> 5) & 31) * 8 + 4, (k & 31) * 8 + 4]
  let boxes = [used]
  const want = n - 2
  while (boxes.length < want) {
    // Split the box with the most pixels × widest side.
    let best = -1, score = -1
    for (let i = 0; i < boxes.length; i++) {
      const bx = boxes[i]
      if (bx.length < 2) continue
      const { range, weight } = spread(bx, hist)
      if (range * weight > score) { score = range * weight; best = i }
    }
    if (best < 0) break
    const bx = boxes[best], { axis } = spread(bx, hist)
    const at = c => (axis === 0 ? (c >> 10) & 31 : axis === 1 ? (c >> 5) & 31 : c & 31)
    bx.sort((a, b) => at(a) - at(b))
    let total = 0
    for (const c of bx) total += hist[c]
    let run = 0, cut = 1
    for (let i = 0; i < bx.length - 1; i++) { run += hist[bx[i]]; if (run >= total / 2) { cut = i + 1; break } }
    boxes.splice(best, 1, bx.slice(0, cut), bx.slice(cut))
  }
  const pal = boxes.filter(b => b.length).map(bx => {
    let r = 0, g = 0, b = 0, w = 0
    for (const c of bx) { const [cr, cg, cb] = colour(c), h = hist[c]; r += cr * h; g += cg * h; b += cb * h; w += h }
    return [Math.round(r / w), Math.round(g / w), Math.round(b / w)]
  })
  pal.push([255, 255, 255], [0, 0, 0])
  return pal
}

function spread(bx, hist) {
  const lo = [31, 31, 31], hi = [0, 0, 0]
  let weight = 0
  for (const c of bx) {
    const v = [(c >> 10) & 31, (c >> 5) & 31, c & 31]
    for (let a = 0; a < 3; a++) { if (v[a] < lo[a]) lo[a] = v[a]; if (v[a] > hi[a]) hi[a] = v[a] }
    weight += hist[c]
  }
  const r = [hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]]
  const axis = r[0] >= r[1] && r[0] >= r[2] ? 0 : r[1] >= r[2] ? 1 : 2
  return { axis, range: r[axis] + 1, weight }
}

/** Nearest palette index for every 15-bit colour, worked out as colours turn up. */
function mapper(pal) {
  const cache = new Int16Array(BINS).fill(-1)
  return (r, g, b) => {
    const k = keyOf(r, g, b)
    let i = cache[k]
    if (i >= 0) return i
    let best = Infinity
    for (let p = 0; p < pal.length; p++) {
      const dr = pal[p][0] - r, dg = pal[p][1] - g, db = pal[p][2] - b, d = 2 * dr * dr + 4 * dg * dg + 3 * db * db
      if (d < best) { best = d; i = p }
    }
    cache[k] = i
    return i
  }
}

/** { width, height, frames: [{ rgba, delay (ms) }] } -> GIF bytes (loops forever). One frame = a still GIF. */
export function encodeGif({ width, height, frames }) {
  const pal = paletteOf(frames)
  const near = mapper(pal)
  const out = new ByteWriter()
  out.str("GIF89a")
  out.u16(width); out.u16(height)
  out.byte(0xf7); out.byte(0); out.byte(0) // global table of 256, 8 bits a channel
  for (let p = 0; p < 256; p++) { const c = pal[p] ?? [0, 0, 0]; out.byte(c[0]); out.byte(c[1]); out.byte(c[2]) }
  if (frames.length > 1) { out.byte(0x21); out.byte(0xff); out.byte(11); out.str("NETSCAPE2.0"); out.byte(3); out.byte(1); out.u16(0); out.byte(0) }
  const n = width * height
  let prev = null
  for (const f of frames) {
    const idx = new Uint8Array(n), px = f.rgba
    for (let i = 0, o = 0; i < n; i++, o += 4) {
      const a = px[o + 3] / 255 // flattened onto black: a meme has no see-through parts
      idx[i] = near(Math.round(px[o] * a), Math.round(px[o + 1] * a), Math.round(px[o + 2] * a))
    }
    // Only the changed rectangle, with pixels that look the same as what is already showing left transparent (a
    // near-miss counts as the same: video-made GIFs shimmer by a shade or two on every frame, which would otherwise
    // store every pixel again). `prev` is what the screen shows, so small misses never add up.
    let x0 = 0, y0 = 0, x1 = width - 1, y1 = height - 1
    let data = idx
    if (prev) {
      const same = new Uint8Array(n)
      x0 = width; y0 = height; x1 = -1; y1 = -1
      for (let y = 0, i = 0; y < height; y++) for (let x = 0; x < width; x++, i++) {
        const a = pal[idx[i]], b = pal[prev[i]]
        const dr = a[0] - b[0], dg = a[1] - b[1], db = a[2] - b[2]
        if (idx[i] === prev[i] || dr * dr + dg * dg + db * db <= SAME) { same[i] = 1; continue }
        if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y
      }
      if (x1 < 0) { x0 = 0; y0 = 0; x1 = 0; y1 = 0 } // nothing changed: one transparent pixel holds the time
      const w = x1 - x0 + 1, h = y1 - y0 + 1
      data = new Uint8Array(w * h)
      for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
        const i = (y0 + y) * width + x0 + x
        if (same[i]) data[y * w + x] = TRANSPARENT
        else { data[y * w + x] = idx[i]; prev[i] = idx[i] }
      }
    } else prev = idx
    const cs = Math.max(2, Math.round((f.delay ?? 100) / 10))
    out.byte(0x21); out.byte(0xf9); out.byte(4)
    out.byte(prev ? 0x05 : 0x04) // disposal 1 (keep), transparent flag on later frames
    out.u16(cs); out.byte(TRANSPARENT); out.byte(0)
    out.byte(0x2c); out.u16(x0); out.u16(y0); out.u16(x1 - x0 + 1); out.u16(y1 - y0 + 1); out.byte(0)
    lzwEncode(8, data, out)
  }
  out.byte(0x3b)
  return out.bytes()
}

/** GIF LZW, written as sub-blocks of up to 255 bytes ending in a 0. */
export function lzwEncode(minCode, data, out) {
  out.byte(minCode)
  const clear = 1 << minCode, eoi = clear + 1
  let size = minCode + 1, next = eoi + 1
  let acc = 0, bits = 0
  const block = new Uint8Array(255)
  let bl = 0
  const flushByte = v => { block[bl++] = v; if (bl === 255) { out.byte(255); out.bytes_(block); bl = 0 } }
  const emit = code => { acc |= code << bits; bits += size; while (bits >= 8) { flushByte(acc & 255); acc >>>= 8; bits -= 8 } }
  const dict = new Map()
  emit(clear)
  if (!data.length) { emit(eoi); if (bits) flushByte(acc & 255); if (bl) { out.byte(bl); out.bytes_(block.subarray(0, bl)) } out.byte(0); return }
  let cur = data[0]
  for (let i = 1; i < data.length; i++) {
    const k = data[i], key = cur * 256 + k
    const hit = dict.get(key)
    if (hit !== undefined) { cur = hit; continue }
    emit(cur)
    if (next < 4096) {
      dict.set(key, next++)
      if (next > (1 << size) && size < 12) size++
    } else {
      emit(clear); dict.clear(); size = minCode + 1; next = eoi + 1
    }
    cur = k
  }
  emit(cur)
  emit(eoi)
  if (bits) flushByte(acc & 255)
  if (bl) { out.byte(bl); out.bytes_(block.subarray(0, bl)) }
  out.byte(0)
}

class ByteWriter {
  constructor() { this.buf = new Uint8Array(1 << 16); this.n = 0 }
  room(k) { if (this.n + k > this.buf.length) { const b = new Uint8Array(Math.max(this.buf.length * 2, this.n + k)); b.set(this.buf.subarray(0, this.n)); this.buf = b } }
  byte(v) { this.room(1); this.buf[this.n++] = v }
  u16(v) { this.byte(v & 255); this.byte((v >> 8) & 255) }
  str(s) { for (let i = 0; i < s.length; i++) this.byte(s.charCodeAt(i)) }
  bytes_(a) { this.room(a.length); this.buf.set(a, this.n); this.n += a.length }
  bytes() { return this.buf.slice(0, this.n) }
}
