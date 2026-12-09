// A photo's or video's size as it shows, for NIP-92 imeta `dim` (group kind 9) and the NIP-17 kind 15 `dim` tag
// (Apple Models/MediaDim.swift, #3380). A phone video is stored landscape with a rotation flag; its `dim` is the size
// after that rotation (a portrait clip is 1080x1920, not 1920x1080). The browser already applies it: createImageBitmap
// reads a photo's EXIF orientation and a <video>'s videoWidth/videoHeight are its turned size. null when the file can't
// be read here (the tag is left out then; nothing is refused for it).

/** A drawable image's size, or null. */
export async function imageSize(file) {
  try { const b = await createImageBitmap(file); const out = { width: b.width, height: b.height }; b.close?.(); return out } catch { return null }
}

/** A video's size after its rotation, from its metadata only (nothing is played), or null. Gives up after `ms`. */
export function videoSize(file, { ms = 10_000 } = {}) {
  if (typeof document === "undefined" || typeof URL?.createObjectURL !== "function") return Promise.resolve(null)
  return new Promise(resolve => {
    let url = null, v = null, timer = null
    const done = out => {
      clearTimeout(timer)
      if (v) { v.onloadedmetadata = v.onerror = null; v.removeAttribute("src"); v.load?.() }
      if (url) URL.revokeObjectURL(url)
      resolve(out)
    }
    try {
      url = URL.createObjectURL(file)
      v = document.createElement("video")
      v.preload = "metadata"; v.muted = true
      v.onloadedmetadata = () => done(v.videoWidth > 0 && v.videoHeight > 0 ? { width: v.videoWidth, height: v.videoHeight } : null)
      v.onerror = () => done(null)
      timer = setTimeout(() => done(null), ms)
      v.src = url
    } catch { done(null) }
  })
}

/** The size of a photo or video by its type, or null for anything else. */
export const mediaSize = file => {
  const t = String(file?.type ?? "")
  return /^image\//.test(t) ? imageSize(file) : /^video\//.test(t) ? videoSize(file) : Promise.resolve(null)
}

/** "WxH" for a size, or undefined. */
export const dimText = s => (s?.width > 0 && s?.height > 0 ? `${Math.round(s.width)}x${Math.round(s.height)}` : undefined)
