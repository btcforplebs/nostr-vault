// A photo outside a note's media box: a group chat photo, an image link in a note's text (NV 3.5 media engine, plan
// W-E5). With Low data off it draws as before, through MediaImage (mesh fallback, "Try again"). In Low data (Logen
// 84f52f3e) it is read through the media engine with a 5 MB cap and drawn at its size; over the cap, or when the
// server won't let the app read its size, it waits for a tap with its size (BigPhotoTile).
import { useState } from "preact/hooks"
import { MediaImage } from "./MediaImage.jsx"
import { BigPhotoTile } from "./BigPhotoTile.jsx"
import { useSmallSrc } from "./small-image.js"
import { liteMedia } from "../net/lite-media.js"
import { LOW_DATA_PHOTO_CAP } from "../net/media-policy.js"
import { failedWhy } from "../net/media-engine.js"

const MAX_H = 400
const slot = el => ({ w: el?.parentElement?.clientWidth || el?.clientWidth || 320, h: MAX_H })

/** `url`; the rest goes on the <img> (class, alt, loading). */
export function EnginePhoto({ url, ...img }) {
  if (!liteMedia()) return <MediaImage item={{ url }} loading="lazy" decoding="async" {...img} />
  return <LowDataPhoto url={url} img={img} />
}

function LowDataPhoto({ url, img }) {
  const [full, setFull] = useState(false)
  const small = useSmallSrc(full ? null : url, { box: slot, fit: "contain", maxBytes: LOW_DATA_PHOTO_CAP })
  if (full) return <MediaImage item={{ url }} decoding="async" {...img} />
  if (!small.ready) return <span ref={small.ref} class="engine-photo-wait" />
  if (small.tooBig != null) return <BigPhotoTile size={small.tooBig} cap={LOW_DATA_PHOTO_CAP} onLoad={() => setFull(true)} maxH={MAX_H} />
  if (small.src === url && /^https:/i.test(url) && failedWhy(url) === "nocors") return <BigPhotoTile size={-1} cap={0} onLoad={() => setFull(true)} maxH={MAX_H} />
  return <MediaImage item={{ url: small.src }} decoding="async" {...img} {...small.hover} />
}
