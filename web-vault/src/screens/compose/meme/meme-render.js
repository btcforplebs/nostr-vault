// Drawing a meme: the picture (a photo, or every frame of a GIF), and the captions on it in white Anton capitals with
// a black outline. The editor's preview and the exported file use the same drawCaption, so what you see is what goes
// up. Anton is the SIL Open Font License font (fonts/OFL.txt), bundled so the page loads no font from elsewhere.
import latin from "./fonts/anton-latin-400-normal.woff2?url"
import latinExt from "./fonts/anton-latin-ext-400-normal.woff2?url"
import { decodeGif, TooBig } from "./gif-decode.js"
import { boxesOnFrame, frameStarts } from "./meme-model.js"

export const FONT = `Anton, Impact, "Arial Narrow", sans-serif`
export const STILL_MAX = 1600 // a still meme's long edge, as the iPhone's
export const GIF_MAX = 480 // an animated meme's long edge
export const GIF_MAX_BYTES = 8 * 1024 * 1024
const DOWNLOAD_MAX = 25 * 1024 * 1024

let fontReady = null
/** Anton, loaded once; a failure falls back to Impact-like system faces rather than blocking the editor. */
export function loadFont() {
  if (fontReady) return fontReady
  if (typeof FontFace !== "function" || !document.fonts) return (fontReady = Promise.resolve())
  const faces = [
    new FontFace("Anton", `url(${latin}) format("woff2")`, { unicodeRange: "U+0000-00FF, U+0131, U+0152-0153, U+02BB-02BC, U+02C6, U+02DA, U+02DC, U+0304, U+0308, U+0329, U+2000-206F, U+20AC, U+2122, U+2191, U+2193, U+2212, U+2215, U+FEFF, U+FFFD" }),
    new FontFace("Anton", `url(${latinExt}) format("woff2")`, { unicodeRange: "U+0100-02BA, U+02BD-02C5, U+02C7-02CC, U+02CE-02D7, U+02DD-02FF, U+0304, U+0308, U+0329, U+1D00-1DBF, U+1E00-1E9F, U+1EF2-1EFF, U+2020, U+20A0-20AB, U+20AD-20C0, U+2113, U+2C60-2C7F, U+A720-A7FF" }),
  ]
  fontReady = Promise.all(faces.map(f => f.load().then(l => document.fonts.add(l)).catch(() => {}))).then(() => {})
  return fontReady
}

/** The caption's lines at `px` font size, wrapped to `maxWidth`; a word longer than the line is cut by letters. */
export function wrap(ctx, text, maxWidth) {
  const lines = []
  for (const para of text.toUpperCase().split("\n")) {
    let line = ""
    for (const word of para.split(/\s+/).filter(Boolean)) {
      const tryLine = line ? `${line} ${word}` : word
      if (ctx.measureText(tryLine).width <= maxWidth) { line = tryLine; continue }
      if (line) lines.push(line)
      line = ""
      let rest = word
      while (ctx.measureText(rest).width > maxWidth && rest.length > 1) {
        let n = rest.length - 1
        while (n > 1 && ctx.measureText(rest.slice(0, n)).width > maxWidth) n--
        lines.push(rest.slice(0, n)); rest = rest.slice(n)
      }
      line = rest
    }
    lines.push(line)
  }
  return lines
}

/** The box's caption on a W×H picture: -> its block's height in px (the editor sizes the box's handle from it). */
export function drawCaption(ctx, box, W, H, { placeholder = "", draw = true } = {}) {
  const text = box.text.trim() ? box.text : placeholder
  const px = box.size * W, lineH = px * 1.12, maxW = box.width * W
  ctx.font = `${px}px ${FONT}`
  ctx.textAlign = "center"; ctx.textBaseline = "middle"
  const lines = text ? wrap(ctx, text, maxW) : [""]
  const height = lines.length * lineH
  if (draw && text) {
    const x = box.cx * W, top = box.cy * H - height / 2
    ctx.save()
    ctx.lineJoin = "round"; ctx.miterLimit = 2
    ctx.lineWidth = Math.max(2, px * 0.14) // half falls outside the letters: a ~7% outline, as the iPhone's
    ctx.strokeStyle = "#000"
    ctx.fillStyle = box.text.trim() ? "#fff" : "rgba(255,255,255,0.55)"
    lines.forEach((l, i) => { const y = top + lineH * (i + 0.5); ctx.strokeText(l, x, y); ctx.fillText(l, x, y) })
    ctx.restore()
  }
  return height
}

/** A template's picture: -> { width, height, frames: [{ image: ImageData | ImageBitmap, delay }], animated }. */
export async function loadPicture(template, { signal } = {}) {
  const r = await fetch(template.image, { signal, credentials: "omit", referrerPolicy: "no-referrer" })
  if (!r.ok) throw new Error("Couldn't load that picture. Try again.")
  const len = Number(r.headers.get("content-length"))
  if (len > DOWNLOAD_MAX) throw new Error("That picture is too big to write on.")
  const bytes = new Uint8Array(await r.arrayBuffer())
  if (bytes.length > DOWNLOAD_MAX) throw new Error("That picture is too big to write on.")
  const isGif = bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46
  if (isGif) {
    try {
      const g = decodeGif(bytes)
      if (g.frames.length > 1) return { width: g.width, height: g.height, animated: true,
        frames: g.frames.map(f => ({ image: new ImageData(f.rgba, g.width, g.height), delay: f.delay })) }
    } catch (e) { if (e instanceof TooBig) throw e }
  } else if (template.gif && typeof ImageDecoder === "function") {
    // An animated WebP original: the browser's own decoder, where it has one.
    const frames = await webpFrames(bytes).catch(() => null)
    if (frames?.length > 1) return { width: frames[0].image.width, height: frames[0].image.height, animated: true, frames }
  }
  const bmp = await createImageBitmap(new Blob([bytes]))
  return { width: bmp.width, height: bmp.height, animated: false, frames: [{ image: bmp, delay: 0 }] }
}

async function webpFrames(bytes) {
  const dec = new ImageDecoder({ data: bytes, type: "image/webp" })
  await dec.tracks.ready
  const n = Math.min(300, dec.tracks.selectedTrack?.frameCount ?? 1), out = []
  for (let i = 0; i < n; i++) {
    const { image } = await dec.decode({ frameIndex: i })
    out.push({ image: await createImageBitmap(image), delay: Math.max(20, Math.round((image.duration ?? 100_000) / 1000)) })
    image.close()
  }
  dec.close()
  return out
}

/** Draws frame `f` of `pic` into `ctx`, `W`×`H`. ImageData can't be scaled, so it goes through a scratch canvas. */
export function drawFrame(ctx, pic, f, W, H) {
  const img = pic.frames[f].image
  if (img instanceof ImageData) {
    if (img.width === W && img.height === H) return ctx.putImageData(img, 0, 0)
    const s = scratch(img.width, img.height)
    s.getContext("2d").putImageData(img, 0, 0)
    ctx.drawImage(s, 0, 0, W, H)
  } else ctx.drawImage(img, 0, 0, W, H)
}
let scratchCanvas = null
function scratch(w, h) {
  scratchCanvas ??= document.createElement("canvas")
  if (scratchCanvas.width !== w || scratchCanvas.height !== h) { scratchCanvas.width = w; scratchCanvas.height = h }
  return scratchCanvas
}
const fit = (w, h, max) => { const s = Math.min(1, max / Math.max(w, h)); return [Math.max(1, Math.round(w * s)), Math.max(1, Math.round(h * s))] }

/** A still meme: a PNG at the picture's own size, at most STILL_MAX. -> File. */
export async function exportPng(pic, boxes) {
  await loadFont()
  const [W, H] = fit(pic.width, pic.height, STILL_MAX)
  const c = document.createElement("canvas"); c.width = W; c.height = H
  const ctx = c.getContext("2d")
  drawFrame(ctx, pic, 0, W, H)
  for (const b of boxes) if (b.text.trim()) drawCaption(ctx, b, W, H)
  const blob = await new Promise(res => c.toBlob(res, "image/png"))
  if (!blob) throw new Error("Couldn't make the picture. Try again.")
  return new File([blob], "meme.png", { type: "image/png" })
}

/** The GIF's frames with captions, at long edge `max`; `every`: keep every n-th frame (its delays folded in). */
export function captionedFrames(pic, boxes, max, every = 1) {
  const [W, H] = fit(pic.width, pic.height, max)
  const c = document.createElement("canvas"); c.width = W; c.height = H
  const ctx = c.getContext("2d", { willReadFrequently: true })
  const { starts } = frameStarts(pic.frames.map(f => f.delay))
  const out = []
  for (let i = 0; i < pic.frames.length; i += every) {
    let delay = 0
    for (let k = i; k < Math.min(pic.frames.length, i + every); k++) delay += pic.frames[k].delay
    ctx.clearRect(0, 0, W, H)
    drawFrame(ctx, pic, i, W, H)
    for (const b of boxesOnFrame(boxes, starts, i)) drawCaption(ctx, b, W, H)
    out.push({ rgba: ctx.getImageData(0, 0, W, H).data, delay })
  }
  return { width: W, height: H, frames: out }
}

/** An animated meme: a GIF at most GIF_MAX px, kept under GIF_MAX_BYTES by going smaller, then fewer frames. */
export async function exportGif(pic, boxes, { encode = encodeHere } = {}) {
  await loadFont()
  let max = Math.min(GIF_MAX, Math.max(pic.width, pic.height)), every = 1
  for (let tries = 0; tries < 8; tries++) {
    const bytes = await encode(captionedFrames(pic, boxes, max, every))
    if (bytes.length <= GIF_MAX_BYTES) return new File([bytes], "meme.gif", { type: "image/gif" })
    if (max > 240) max = Math.round(max * 0.8)
    else every *= 2
  }
  throw new Error("That GIF is too long to make into a meme under 8 MB.")
}

/** Encoded here, on the page's thread: a worker's script URL is a Trusted Types sink the vault's CSP only opens for
 *  its own sw.js (security/trusted-types.js). A pause first lets the editor show it's working. */
async function encodeHere(job) {
  await new Promise(r => setTimeout(r, 30))
  return (await import("./gif-encode.js")).encodeGif(job)
}
