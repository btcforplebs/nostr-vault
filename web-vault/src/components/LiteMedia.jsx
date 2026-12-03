// A note's photo or video while media is light (net/lite-media.js: the guide, or a slow link): thumbnails only, no
// autoplay. A photo draws its imeta `thumb` when the note names one; else a tile that loads the photo when tapped. A
// tap on a drawn photo opens the lightbox as before. A video never plays or preloads by itself.
import { useState } from "preact/hooks"
import { MediaImage } from "./MediaImage.jsx"
import { imetaPreview } from "./grid-thumb.js"

export const TAP_TO_LOAD = "Tap to load photo"

export function LitePicture({ item, tags, author, onOpen }) {
  const thumb = imetaPreview(item.url, tags).thumb
  const [full, setFull] = useState(false)
  const [thumbOk, setThumbOk] = useState(true)
  if (full) return <button type="button" class="media-tap" aria-label="View image" onClick={onOpen}>
    <MediaImage item={item} author={author} loading="lazy" decoding="async" width={item.width} height={item.height} />
  </button>
  if (thumb && thumbOk) return <button type="button" class="media-tap" aria-label="View image" onClick={onOpen}>
    <img src={thumb} alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onError={() => setThumbOk(false)} />
  </button>
  return <button type="button" class="media-tap media-lite" onClick={() => setFull(true)}>
    <span class="media-lite-label">{TAP_TO_LOAD}</span>
  </button>
}

/** A video that waits for its play control, reading nothing until then; its poster when the note names one. */
export function LiteVideo({ item, tags }) {
  const p = imetaPreview(item.url, tags)
  return <video class="media-video" src={item.url} poster={p.thumb ?? p.image} muted playsinline controls preload="none" />
}
