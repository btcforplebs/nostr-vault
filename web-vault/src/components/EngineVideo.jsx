// A network video in a note, a group chat or the lightbox (NV 3.5 media engine; Logen 84f52f3e): it never plays by
// itself. Up to 10 MB (imeta `size`, else a HEAD) it loads ahead and plays on a tap; over 10 MB, size unknown, or in
// Low data, only its still shows (imeta `thumb`/`image`, else a plain tile with the size) and nothing of the video is
// read until the tap. Rules: net/media-policy.js videoPlan.
import { useEffect, useState } from "preact/hooks"
import { InlineVideo } from "./MediaParts.jsx"
import { imetaPreview } from "./grid-thumb.js"
import { liteMedia } from "../net/lite-media.js"
import { videoPlan } from "../net/media-policy.js"
import { sizeOf } from "../net/media-engine.js"
import { photoSize } from "./BigPhotoTile.jsx"

const web = u => typeof u === "string" && /^https:\/\//i.test(u)

/** `url`; `tags`: the note's (imeta size, thumb); `size`/`poster`: when the caller knows them (a chat message).
 *  `minimize`, `extras`: as InlineVideo. */
export function EngineVideo({ url, tags, size: known, poster: given, minimize = null, extras = null }) {
  const p = imetaPreview(url, tags)
  const poster = given ?? p.thumb ?? p.image
  const low = liteMedia()
  const said = known ?? p.size
  const [size, setSize] = useState(said)
  const [tapped, setTapped] = useState(false)
  const needSize = !low && !(said > 0) && web(url)
  const [asked, setAsked] = useState(!needSize)
  useEffect(() => {
    setSize(said); setTapped(false); setAsked(!needSize)
    if (!needSize) return
    let live = true
    sizeOf(url).then(n => { if (live) { setSize(n); setAsked(true) } })
    return () => { live = false }
  }, [url])
  const plan = videoPlan({ size, lowData: low })
  if (tapped || (asked && plan.element)) {
    return <InlineVideo src={url} poster={poster} preload={tapped ? "auto" : plan.preload} play={tapped} minimize={minimize} extras={extras} />
  }
  return <VideoStill poster={poster} size={asked ? size : undefined} onTap={() => setTapped(true)} />
}

/** The still in a video's place: its poster or a plain tile, the play mark, and the size when known. */
export function VideoStill({ poster, size, onTap }) {
  const label = size > 0 ? `Play video, ${photoSize(size)}` : "Play video"
  return (
    <button type="button" class="media-tap video-still" data-media-wait="video" aria-label={label} onClick={e => { e.stopPropagation(); e.preventDefault(); onTap() }}>
      <StillImage poster={poster} />
      <span class="video-still-play" aria-hidden="true"><svg viewBox="0 0 24 24" width="28" height="28" fill="currentColor"><path d="M7 4.5v15l13-7.5z" /></svg></span>
      {size > 0 && <span class="video-still-size" aria-hidden="true">{photoSize(size)}</span>}
    </button>
  )
}

/** The poster, or the plain tile when there is none or it fails. */
function StillImage({ poster }) {
  const [ok, setOk] = useState(true)
  return poster && ok ? <img src={poster} alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onError={() => setOk(false)} /> : <span class="video-still-blank" />
}
