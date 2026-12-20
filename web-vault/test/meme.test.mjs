// The compose Meme editor's pure parts (screens/compose/meme): GIF decode/encode round trip with timing, the palette
// keeping white and black, text-box ranges, frame timing, Imgflip and nostr.build decoding.
import { test } from "node:test"
import assert from "node:assert/strict"
import { decodeGif, lzw, MAX_FRAMES, TooBig } from "../src/screens/compose/meme/gif-decode.js"
import { encodeGif, lzwEncode, paletteOf } from "../src/screens/compose/meme/gif-encode.js"
import { boxesOnFrame, frameAt, frameStarts, MIN_SPAN, newBox, ranged, scaled, startingBoxes, MAX_WIDTH } from "../src/screens/compose/meme/meme-model.js"
import { decodeImgflip, filterTemplates, templateOfGif } from "../src/screens/compose/meme/templates.js"
import { decodeGifs, gifAttachment, GifSearchError, searchGifs } from "../src/screens/compose/meme/gif-search.js"

const frame = (w, h, fn, delay) => {
  const rgba = new Uint8ClampedArray(w * h * 4)
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) { const [r, g, b] = fn(x, y), o = (y * w + x) * 4; rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255 }
  return { rgba, delay }
}

test("LZW round trip, including runs past the 4096-code table reset", () => {
  const data = new Uint8Array(70_000)
  let s = 7
  for (let i = 0; i < data.length; i++) { s = (s * 1103515245 + 12345) >>> 0; data[i] = (s >>> 16) % 200 }
  const out = []
  const w = { byte: v => out.push(v), bytes_: a => out.push(...a) }
  lzwEncode(8, data, w)
  // undo the sub-blocks
  const raw = []
  let i = 1
  while (out[i]) { raw.push(...out.slice(i + 1, i + 1 + out[i])); i += out[i] + 1 }
  assert.deepEqual(lzw(8, Uint8Array.from(raw), data.length), data)
})

test("an animated GIF encodes and decodes back with its frame timing", () => {
  const W = 40, H = 30
  const frames = [
    frame(W, H, (x, y) => [x * 6, y * 8, 100], 70),
    frame(W, H, (x, y) => (x > 10 && x < 20 ? [255, 255, 255] : [x * 6, y * 8, 100]), 130),
    frame(W, H, () => [0, 0, 0], 40),
  ]
  const bytes = encodeGif({ width: W, height: H, frames })
  const g = decodeGif(bytes)
  assert.equal(g.width, W); assert.equal(g.height, H)
  assert.deepEqual(g.frames.map(f => f.delay), [70, 130, 40])
  // White stays pure white and black pure black (the lettering).
  const at = (f, x, y) => [...g.frames[f].rgba.slice((y * W + x) * 4, (y * W + x) * 4 + 3)]
  assert.deepEqual(at(1, 15, 5), [255, 255, 255])
  assert.deepEqual(at(2, 3, 3), [0, 0, 0])
  // Unchanged pixels carried over from the frame before (frame 2's outside of the white bar matches frame 1).
  assert.deepEqual(at(1, 2, 2), at(0, 2, 2))
  for (let k = 0; k < 3; k++) assert.ok(Math.abs(at(0, 30, 20)[k] - [180, 160, 100][k]) <= 24)
})

test("a decoded frame's tiny delay plays at 100 ms, as browsers do", () => {
  const bytes = encodeGif({ width: 2, height: 2, frames: [frame(2, 2, () => [9, 9, 9], 30), frame(2, 2, () => [200, 0, 0], 30)] })
  // Made by another tool: delays of 1 and 0 hundredths.
  let seen = 0
  for (let i = 0; i < bytes.length - 5; i++) if (bytes[i] === 0x21 && bytes[i + 1] === 0xf9 && bytes[i + 2] === 4) { bytes[i + 4] = seen++ ? 0 : 1; bytes[i + 5] = 0 }
  assert.equal(seen, 2)
  assert.deepEqual(decodeGif(bytes).frames.map(f => f.delay), [100, 100])
})

test("the palette always has white and black, and at most 256 colours", () => {
  const p = paletteOf([frame(64, 64, (x, y) => [x * 4, y * 4, (x + y) * 2], 100)])
  assert.ok(p.length <= 256)
  assert.deepEqual(p.at(-2), [255, 255, 255]); assert.deepEqual(p.at(-1), [0, 0, 0])
})

test("a GIF with too many frames is refused, not held", () => {
  const f = frame(1, 1, () => [1, 2, 3], 50)
  const bytes = encodeGif({ width: 1, height: 1, frames: Array.from({ length: MAX_FRAMES + 1 }, () => f) })
  assert.throws(() => decodeGif(bytes), TooBig)
  assert.throws(() => decodeGif(new Uint8Array([1, 2, 3])), /not a whole GIF/)
})

test("text boxes: starting layout, resize limits, show ranges", () => {
  assert.equal(startingBoxes(1).length, 1); assert.equal(startingBoxes(2).length, 2); assert.equal(startingBoxes(7).length, 3)
  const b = newBox(0.5, 0.5)
  assert.equal(scaled(b, 50).width, MAX_WIDTH)
  let r = ranged(b, "from", 0.4)
  assert.equal(r.from, 0.4)
  r = ranged(r, "to", 0.1) // can't cross: held MIN_SPAN after from
  assert.ok(Math.abs(r.to - (0.4 + MIN_SPAN)) < 1e-9)
  assert.equal(ranged(b, "from", -3).from, 0)
})

test("frame timing: which frame shows at a point, and which boxes are on each frame", () => {
  const { starts, total } = frameStarts([100, 300, 100])
  assert.equal(total, 500)
  assert.deepEqual(starts, [0, 0.2, 0.8])
  assert.equal(frameAt(starts, 0.5), 1); assert.equal(frameAt(starts, 0.95), 2); assert.equal(frameAt(starts, 0), 0)
  const early = { ...newBox(0.5, 0.1), text: "early", from: 0, to: 0.3 }, late = { ...newBox(0.5, 0.9), text: "late", from: 0.75, to: 1 }
  const blank = { ...newBox(0.5, 0.5), text: "  " }
  assert.deepEqual(boxesOnFrame([early, late, blank], starts, 0).map(b => b.text), ["early"])
  assert.deepEqual(boxesOnFrame([early, late, blank], starts, 1).map(b => b.text), [])
  assert.deepEqual(boxesOnFrame([early, late, blank], starts, 2).map(b => b.text), ["late"])
})

test("Imgflip: only https imgflip.com images, filtered by every word", () => {
  const list = decodeImgflip({ success: true, data: { memes: [
    { id: "1", name: "Drake Hotline Bling", url: "https://i.imgflip.com/30b1gx.jpg", width: 1200, height: 1200, box_count: 2 },
    { id: "2", name: "Evil", url: "https://evil.example/x.jpg", width: 10, height: 10 },
    { id: "3", name: "Plain", url: "http://i.imgflip.com/x.jpg", width: 10, height: 10 },
    { id: "4", name: "Distracted Boyfriend", url: "https://i.imgflip.com/1ur9b0.jpg", width: 1200, height: 800, box_count: 3 },
  ] } })
  assert.deepEqual(list.map(t => t.id), ["imgflip:1", "imgflip:4"])
  assert.deepEqual(filterTemplates(list, "boy DIST").map(t => t.name), ["Distracted Boyfriend"])
  assert.equal(filterTemplates(list, "  ").length, 2)
  assert.throws(() => decodeImgflip({ success: false }))
})

test("nostr.build GIFs: only its own host, a 403 says the site isn't switched on, a pick posts its link", async () => {
  const item = { id: "a.gif", url: "https://gifs.nostr.build/a.gif", width: 200, height: 100, bytes: 5000, format: "gif", title: "wave",
    previews: { w240: { animated: "https://gifs.nostr.build/anim/w240/a.gif", still: "https://gifs.nostr.build/still/w240/a.gif" } } }
  const bad = { ...item, id: "b", url: "https://elsewhere.example/b.gif" }
  const got = decodeGifs({ items: [item, bad] })
  assert.equal(got.length, 1)
  assert.equal(templateOfGif(got[0]).gif, true)
  const a = gifAttachment(got[0], 9)
  assert.deepEqual([a.url, a.mime, a.width, a.size, a.alt, a.status], [item.url, "image/gif", 200, 5000, "wave", "done"])
  let asked = ""
  await searchGifs("hi there", { page: 1, meme: true, fetchImpl: async u => { asked = u; return { ok: true, json: async () => ({ items: [item] }) } } })
  assert.match(asked, /q=hi\+there&limit=24&offset=24&max_bytes=5242880/)
  await assert.rejects(searchGifs("x", { fetchImpl: async () => ({ ok: false, status: 403 }) }), e => e instanceof GifSearchError && /switched on/.test(e.message))
})

test("Magic paste: a copied GIF wins over its PNG copy; nothing on the clipboard says so", async () => {
  const { pastedMedia, NOTHING, NO_BUTTON_PASTE } = await import("../src/screens/compose/magic-paste.js")
  const item = types => ({ types, getType: async t => new Blob([t], { type: t }) })
  const files = await pastedMedia({ read: async () => [item(["image/png", "image/gif"]), item(["text/plain"]), item(["video/mp4"])] })
  assert.deepEqual(files.map(f => f.type), ["image/gif", "video/mp4"])
  await assert.rejects(pastedMedia({ read: async () => [item(["text/plain"])] }), new RegExp(NOTHING))
  await assert.rejects(pastedMedia({}), e => e.message === NO_BUTTON_PASTE)
})

test("hostile GIF headers are refused before any work (Tron #3972)", () => {
  const ok = encodeGif({ width: 4, height: 4, frames: [frame(4, 4, () => [1, 2, 3], 50)] })
  const at = ok.indexOf(0x2c, 13 + 768) // first image descriptor, after the global table
  const bad = ok.slice(); bad[at + 10] = 30 // LZW min code size 30
  assert.throws(() => decodeGif(bad), /not a whole GIF/)
  const wide = ok.slice(); wide[at + 5] = 0xff; wide[at + 6] = 0xff // frame 65535 wide on a 4 px screen
  assert.throws(() => decodeGif(wide), /not a whole GIF/)
  const huge = ok.slice(); huge[6] = 0x30; huge[7] = 0x75; huge[8] = 0x30; huge[9] = 0x75 // 30000 × 30000 screen
  assert.throws(() => decodeGif(huge), TooBig)
})
