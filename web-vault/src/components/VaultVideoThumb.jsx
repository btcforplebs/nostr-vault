// A video's thumbnail on a "Vault" line (VaultScreen ActivityRow): a small square like the line's pictures, with the
// play mark. It is never a player: it is not a link or a button, so a tap falls through to the line, which opens the
// note (Logen 17792f64), where the video plays.
// What fills the square: the poster (a video's imeta thumb/image, a YouTube video's thumbnail), else, for a video file
// from you or a follow, its first frame (only the file's start is read: preload metadata), else the plain tile.
// Nothing loads for a stranger (`load` false): their server would learn your IP and when you read the line. Low data:
// no first frame either.
import { useState } from "preact/hooks"
import { liteMedia } from "../net/lite-media.js"

/** `item`: { url, type: "video" | "youtube", poster? } (net/vault-row-media.js); `load`: the line's author is trusted. */
export function VaultVideoThumb({ item, load = false, lowData = liteMedia() }) {
  const [bad, setBad] = useState(false)
  const label = item.type === "youtube" ? "YouTube video" : "Video"
  const fill = !load ? null
    : item.poster && !bad ? <img src={item.poster} alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onError={() => setBad(true)} />
    : item.type === "video" && !lowData ? <video src={`${item.url}#t=0.1`} preload="metadata" muted playsInline disablePictureInPicture tabIndex={-1} aria-hidden="true" />
    : null
  return (
    <span class="vault-video-thumb" role="img" aria-label={label} title={label}>
      {fill}
      <span class="vault-video-play" aria-hidden="true"><svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor"><path d="M7 4.5v15l13-7.5z" /></svg></span>
    </span>
  )
}
