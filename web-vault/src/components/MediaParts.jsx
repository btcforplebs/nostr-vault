// Pieces NoteMedia and MediaLightbox share.
import { useEffect, useRef } from "preact/hooks"
import { MinimizeButton } from "./MinimizeVideo.jsx"
import { VideoExtras } from "./VideoExtras.jsx"

/** A video in a note: muted until tapped, looping, with controls. It never plays by itself (Logen 84f52f3e, NV 3.5 media engine):
 *  it waits for its play control, or `play` (it was just tapped: EngineVideo.jsx) starts it once mounted. `preload`:
 *  what it reads before then ("auto" for a small one, "metadata", "none"); `poster`: its still. `minimize`: { meta, onDone? } draws a Minimize over it
 *  (MinimizeVideo.jsx). `sound` with `at`: a minimized clip opened again, playing with sound from `at` seconds.
 *  `extras`: { mode, active } draws speed, ∓10 s and swipe-to-seek over it (VideoExtras.jsx): the lightbox only, never
 *  the feed tile. */
export function InlineVideo({ src, minimize = null, sound = false, at = 0, extras = null, preload = "metadata", poster, play = false }) {
  const ref = useRef()
  useEffect(() => {
    const v = ref.current
    if (!v || !sound) return
    // Opened from the player bar: a tap asked for it, so it plays with sound whatever Autoplay says; a browser that
    // still refuses sound gets it muted, with the controls there.
    const go = () => {
      if (at > 0) v.currentTime = at
      v.muted = false
      v.play()?.catch?.(() => { v.muted = true; v.play()?.catch?.(() => {}) })
    }
    if (v.readyState >= 1) go(); else v.addEventListener("loadedmetadata", go, { once: true })
    return () => v.removeEventListener("loadedmetadata", go)
  }, [src, sound])
  useEffect(() => {
    const v = ref.current
    if (!v || sound || !play) return
    // Tapped: a tap on play is a choice to watch, so it plays with sound (Logen 12-14). A browser that refuses sound
    // gets it muted; one that refuses even that leaves the controls there.
    v.muted = false
    v.play()?.catch?.(() => { v.muted = true; v.play()?.catch?.(() => {}) })
  }, [src, play])
  const video = <video ref={ref} class={extras ? "media-video vx-video" : "media-video"} src={src} muted={!sound} loop={!sound} playsinline controls preload={sound || play ? "auto" : preload} poster={poster} />
  if (!minimize && !extras) return video
  return (
    <span class="video-min-box">
      {video}
      {minimize && <MinimizeButton video={() => ref.current} url={src} meta={minimize.meta} onDone={minimize.onDone} overlay />}
      {extras && <VideoExtras key={src} video={ref} mode={extras.mode} active={extras.active} />}
    </span>
  )
}

export const Chevron = ({ left = false }) => (
  <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <path d={left ? "M15 5l-7 7 7 7" : "M9 5l7 7-7 7"} />
  </svg>
)
