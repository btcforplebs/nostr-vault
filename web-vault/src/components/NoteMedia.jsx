// A note's images and videos under its text, as iOS FeedNoteRow+Media.swift: one item full width, at most 400 tall;
// its height held from the first draw (HeldMedia.jsx); several a swipeable carousel 400 tall with a page indicator, every page filling it. A tap on an image opens them
// all full screen (MediaLightbox, iOS FeedMediaViewer). Cards don't open their thread on a tap in `.media-box`, except
// on the empty space beside a lone photo (`.media-one`), which is the post's.
import { useEffect, useRef, useState } from "preact/hooks"
import { HeldMedia } from "./HeldMedia.jsx"
import { mediaShapes } from "../net/media-shapes.js"
import { MediaLightbox } from "./MediaLightbox.jsx"
import { Chevron } from "./MediaParts.jsx"
import { EngineVideo } from "./EngineVideo.jsx"
import { MediaImage } from "./MediaImage.jsx"
import { pageOf, scrollToPage } from "./pager.js"
import { PHOTO_CAP_BYTES, useSmallSrc } from "./small-image.js"
import { BigPhotoTile } from "./BigPhotoTile.jsx"
import { imetaPreview, photoThumb } from "./grid-thumb.js"
import { LitePicture } from "./LiteMedia.jsx"
import { inGuide, liteMedia } from "../net/lite-media.js"

// Vite only: the node tests load this file without a CSS loader, and there import.meta.env is undefined.
if (import.meta.env) import("../styles/media.css")

const MAX_DOTS = 10 // past this the "2/14" counter says it; a row of dots wouldn't fit

/** `items`: [{ url, type: "image" | "video", width?, height?, x? }] (noteMedia); `author`: the note's pubkey, whose
 *  10063 may name a mesh vault for a photo its server can't serve (MediaImage). `tags`: the note's, for the imeta
 *  thumbs drawn while media is light (net/lite-media.js). */
export function NoteMedia({ items, author, tags }) {
  const [open, setOpen] = useState(-1)
  return (
    <div class="media-box">
      {items.length === 1
        ? <div class="media-one"><HeldMedia key={items[0].url} url={items[0].url} said={items[0]} cls="one" photo={items[0].type !== "video"}>
            <MediaItem item={items[0]} author={author} tags={tags} onOpen={() => setOpen(0)} />
          </HeldMedia></div>
        : <MediaCarousel items={items} author={author} tags={tags} onOpen={setOpen} />}
      {open >= 0 && <MediaLightbox items={items} author={author} start={open} onClose={() => setOpen(-1)} />}
    </div>
  )
}

/** The slot an image fills: the card's width, at most MAX_H tall (media.css .media-one, .media-slide). */
const MAX_H = 400
const slot = el => ({ w: el?.parentElement?.clientWidth || el?.clientWidth || 0, h: MAX_H })

function MediaItem({ item, author, tags, onOpen, fit = "contain" }) {
  // A video: its still until a tap, loaded ahead only when small (EngineVideo.jsx, Low data included). Thumbnails only
  // during the guide (net/lite-media.js, Logen go ee12548d).
  if (item.type === "video") return <EngineVideo url={item.url} tags={tags} minimize={{ meta: { author } }} />
  const lite = liteMedia()
  if (lite && inGuide()) return <LitePicture item={item} tags={tags} author={author} onOpen={onOpen} />
  // Low data: the small copy when there is one (imeta thumb, the host's own), else the capped original as always.
  const small = lite ? photoThumb(item.url, tags) : undefined
  if (small) return <SmallFirst small={small} item={item} author={author} tags={tags} onOpen={onOpen} fit={fit} />
  return <MediaPicture item={item} author={author} tags={tags} onOpen={onOpen} fit={fit} />
}

/** Low data: the photo's small copy, the lightbox has the full size; a copy that fails gives way to the photo. */
function SmallFirst({ small, item, author, tags, onOpen, fit }) {
  const [ok, setOk] = useState(true)
  if (!ok) return <MediaPicture item={item} author={author} tags={tags} onOpen={onOpen} fit={fit} />
  return <button type="button" class="media-tap" aria-label="View image" onClick={onOpen}>
    <img src={small} alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onError={() => setOk(false)} width={item.width} height={item.height} />
  </button>
}

/** A photo over PHOTO_CAP_BYTES waits for a tap (BigPhotoTile): known from the note's imeta `size` before anything is
 *  fetched, else from the server's answer before its body (small-image.js). After the tap it loads as any other. */
function MediaPicture({ item, author, tags, onOpen, fit }) {
  const [load, setLoad] = useState(false)
  const said = imetaPreview(item.url, tags).size
  if (!load && said > PHOTO_CAP_BYTES) return <BigPhotoTile size={said} item={item} onLoad={() => setLoad(true)} maxH={MAX_H} />
  return <DrawnPicture key={load ? "all" : "capped"} item={item} author={author} onOpen={onOpen} fit={fit} cap={load ? 0 : PHOTO_CAP_BYTES} onBig={() => setLoad(true)} />
}

/** Drawn at the size it is shown, a GIF as a still that plays on hover (small-image.js); the lightbox has the original. */
function DrawnPicture({ item, author, onOpen, fit, cap, onBig }) {
  const small = useSmallSrc(item.url, { box: slot, fit, maxBytes: cap })
  // The original's own size, read while making its still: the row's height the next time it is drawn.
  useEffect(() => { if (small.width) mediaShapes.set(item.url, small.width, small.height) }, [item.url, small.width, small.height])
  if (small.ready && small.tooBig != null) return <BigPhotoTile size={small.tooBig} item={item} onLoad={onBig} maxH={MAX_H} />
  const ratio = item.width > 0 && item.height > 0 ? { aspectRatio: `${item.width} / ${item.height}`, maxHeight: MAX_H } : null
  return (
    <button type="button" class="media-tap" aria-label="View image" onClick={onOpen} {...small.hover}>
      {small.ready
        ? <MediaImage item={small.src === item.url ? item : { ...item, url: small.src }} author={author} loading="lazy" decoding="async" width={item.width} height={item.height} />
        : <span ref={small.ref} style={{ display: "block", width: "100%", ...ratio }} />}
    </button>
  )
}

function MediaCarousel({ items, author, tags, onOpen }) {
  const track = useRef(), [at, setAt] = useState(0), n = items.length
  const go = i => scrollToPage(track.current, i, n)
  return (
    <div class="media-carousel" role="group" aria-roledescription="carousel" aria-label={`${n} photos and videos`}>
      <div class="media-track" ref={track} onScroll={() => setAt(pageOf(track.current))}>
        {items.map((it, i) => (
          <div key={it.url} class="media-slide" role="group" aria-roledescription="slide" aria-label={`${i + 1} of ${n}`}>
            <MediaItem item={it} author={author} tags={tags} onOpen={() => onOpen(i)} fit="cover" />
          </div>
        ))}
      </div>
      {at > 0 && <button type="button" class="media-nav prev" aria-label="Previous" onClick={() => go(at - 1)}><Chevron left /></button>}
      {at < n - 1 && <button type="button" class="media-nav next" aria-label="Next" onClick={() => go(at + 1)}><Chevron /></button>}
      <span class="media-count" aria-live="polite">{at + 1}/{n}</span>
      {n <= MAX_DOTS && <div class="media-dots" aria-hidden="true">{items.map((_, i) => <span key={i} class={i === at ? "on" : undefined} />)}</div>}
    </div>
  )
}
