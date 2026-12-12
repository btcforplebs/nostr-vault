// The Media feed's grid (net/media.js): square tiles, three across on a phone and more on a wide window, each the
// first image or video of a note, with a mark for a video or for several. A tap opens the note's thread, as on the
// iPhone (FeedView+MediaGrid.swift). A photo draws its imeta `thumb` when the note names one, else the original drawn
// at tile size (Low data: not over 5 MB); a
// video draws its poster (imeta `thumb` or `image`) or a plain tile, never the video, so no video bytes load until the
// note is opened (grid-thumb.js). A photo whose server lost it, or a .fips one, comes from the author's mesh vault
// (MediaImage), as in the note itself.
import { useState } from "preact/hooks"
import { MediaImage } from "./MediaImage.jsx"
import { imageItem } from "../net/note-media.js"
import { imetaPreview, photoThumb, videoPoster } from "./grid-thumb.js"
import { inGuide, liteMedia } from "../net/lite-media.js"
import { LOW_DATA_PHOTO_CAP, photoPlan } from "../net/media-policy.js"
import { failedWhy } from "../net/media-engine.js"
import { useSmallSrc } from "./small-image.js"
import { photoSize } from "./BigPhotoTile.jsx"

export function MediaGrid({ tiles }) {
  return (
    <div class="media-grid">
      {tiles.map(t => (
        <a key={t.id} class="media-tile" href={`#/thread/${t.id}`} aria-label={`${t.type === "video" ? "Video" : "Image"} note${t.count > 1 ? `, ${t.count} items` : ""}`}>
          {t.type === "video"
            ? <VideoPoster src={videoPoster(t.url, t.note?.tags)} />
            : <GridPhoto item={imageItem(t.url, t.note?.tags)} thumb={photoThumb(t.url, t.note?.tags)} size={imetaPreview(t.url, t.note?.tags).size} author={t.note?.pubkey} />}
          {(t.count > 1 || t.type === "video") && <span class="media-mark" aria-hidden="true">{t.count > 1 ? <StackIcon /> : <PlayIcon />}</span>}
        </a>
      ))}
    </div>
  )
}

/** A photo tile: the small copy first; if it fails, the original drawn at tile size through the media engine (last in
 *  its queue, stopped when scrolled away), which keeps MediaImage's mesh fallback. In Low data (Logen 84f52f3e) an
 *  original over 5 MB is never read: the tile shows its size and the tap opens the note. `size`: imeta bytes, if any. */
export function GridPhoto({ item, thumb, author, size }) {
  const [small, setSmall] = useState(true)
  if (thumb && small) return <img key={thumb} src={thumb} alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onError={() => setSmall(false)} />
  // Thumbnails only during the guide (net/lite-media.js): no thumb, a plain tile; the note has it.
  if (inGuide()) return null
  const plan = photoPlan({ purpose: "grid", size, lowData: liteMedia() })
  if (plan.source === "tap") return <GridSizeTile size={size} />
  return <GridOriginal item={item} author={author} cap={plan.cap} />
}

const tileBox = el => { const w = el?.clientWidth || 130; return { w, h: el?.clientHeight || w } }

function GridOriginal({ item, author, cap }) {
  const small = useSmallSrc(item.url, { box: tileBox, fit: "cover", maxBytes: cap, pri: 2 })
  if (!small.ready) return <span ref={small.ref} class="grid-wait" />
  if (small.tooBig != null) return <GridSizeTile size={small.tooBig} />
  // Low data and the server won't let the app read it (no CORS): its size is unknown, so it isn't drawn either.
  if (cap && small.src === item.url && failedWhy(item.url) === "nocors") return <GridSizeTile />
  return <MediaImage item={small.src === item.url ? item : { ...item, url: small.src }} author={author} loading="lazy" decoding="async" {...small.hover} />
}

/** Low data: a photo too big to load here, with its size ("6.2 MB", "over 5 MB", or just "Photo"). */
export const GridSizeTile = ({ size }) => (
  <span class="grid-size" data-media-wait="big">{size === undefined ? "Photo" : photoSize(size, LOW_DATA_PHOTO_CAP)}</span>
)

/** A video in a grid that isn't the Media feed's (Vault › In your notes): its poster and the play mark, no video. */
export const GridVideo = ({ poster }) => <><VideoPoster src={poster} /><span class="media-mark" aria-hidden="true"><PlayIcon /></span></>

/** A video tile's still, or nothing (the tile's own background and the play mark) when there is none or it fails. */
function VideoPoster({ src }) {
  const [ok, setOk] = useState(true)
  return src && ok ? <img src={src} alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onError={() => setOk(false)} /> : null
}

const PlayIcon = () => <svg viewBox="0 0 24 24" width="12" height="12" fill="currentColor"><path d="M7 4.5v15l13-7.5z" /></svg>
const StackIcon = () => (
  <svg viewBox="0 0 24 24" width="12" height="12" fill="currentColor"><path d="M8 3h13v13H8z" /><path d="M3 8h3v10a2 2 0 0 0 2 2h10v1H3z" /></svg>
)
