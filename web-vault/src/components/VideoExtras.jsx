// Speed, ∓10 s and swipe-to-seek over one <video> (rules in video-controls.js): the lightbox, the Vault viewer and
// Reels, never the feed tile. Drawn as a sibling of the video, inside its positioned box. The browser's own controls
// stay underneath where the video has them. `mode`: "swipe" (rule 1: a plain sideways swipe seeks; nothing pages
// sideways here) or "hold" (rule 2: hold still, then slide; a quick swipe still pages). `active`: the page on screen,
// the one J / K / L drive. `video`: a ref to the element, already drawn when this mounts. A live stream (or `live`) gets only a LIVE badge.
import { useEffect, useRef, useState } from "preact/hooks"
import { JUMP, clock, holdTouch, HOLD_MS, inControlsStrip, isLiveVideo, jumpTarget, keyAction, moveTouch, nextSpeed,
  signedClock, speedLabel, startTouch, touchTarget } from "./video-controls.js"

if (import.meta.env) import("../styles/video-extras.css")

const IDLE_MS = 3000 // the bar fades this long after the last touch while the video plays (the iPhone's 3 s)

const Jump = ({ back }) => (
  <svg viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <path d={back ? "M4 12a8 8 0 1 0 2.4-5.7M4 4v4h4" : "M20 12a8 8 0 1 1-2.4-5.7M20 4v4h-4"} />
    <text x="12" y="15.2" text-anchor="middle" font-size="7.5" font-weight="700" fill="currentColor" stroke="none">{JUMP}</text>
  </svg>
)

export function VideoExtras({ video, mode = "swipe", active = true, live = false }) {
  const [, redraw] = useState(0)
  const [rate, setRate] = useState(1)
  const [shown, setShown] = useState(true)
  const [seek, setSeek] = useState(null) // { to, offset } while a finger seeks
  const idle = useRef(0)
  const el = () => video?.current
  const isLive = live || isLiveVideo(el())

  const poke = () => {
    setShown(true)
    clearTimeout(idle.current)
    idle.current = setTimeout(() => { const v = el(); if (v && !v.paused) setShown(false) }, IDLE_MS)
  }

  // Follow the element: its speed (also set from the browser's own menu), its length (live shows once known), play.
  useEffect(() => {
    const v = el()
    if (!v) return
    const sync = () => { setRate(v.playbackRate || 1); redraw(n => n + 1) }
    const evs = ["ratechange", "durationchange", "loadedmetadata", "play", "pause"]
    evs.forEach(e => v.addEventListener(e, e === "play" || e === "pause" ? poke : sync))
    sync(); poke()
    return () => { evs.forEach(e => v.removeEventListener(e, e === "play" || e === "pause" ? poke : sync)); clearTimeout(idle.current) }
  }, [video])

  // The touch: rule 1 or rule 2, seeking on release. Native listeners, so a seeking move can stop the page's scroll.
  useEffect(() => {
    const v = el()
    if (!v || isLive) return
    let s = null, timer = 0
    const width = () => v.getBoundingClientRect?.().width || v.clientWidth || 0
    const show = () => { const t = s && touchTarget(s, width(), v.duration); setSeek(t) }
    const down = e => {
      poke()
      const p = e.touches?.[0]
      if (!p || e.touches.length !== 1 || inControlsStrip(v, p.clientY) || !Number.isFinite(v.duration)) { s = null; return }
      s = startTouch(mode, p.clientX, p.clientY, e.timeStamp || Date.now(), v.currentTime)
      clearTimeout(timer)
      if (mode === "hold") timer = setTimeout(() => {
        if (!s) return
        s = holdTouch(s, s.t0 + HOLD_MS)
        if (s.phase === "armed") { globalThis.navigator?.vibrate?.(10); show() }
      }, HOLD_MS)
    }
    const move = e => {
      const p = e.touches?.[0]
      if (!s || !p) return
      if (e.touches.length !== 1) { s = null; setSeek(null); return }
      s = moveTouch(s, p.clientX, p.clientY, e.timeStamp || Date.now())
      if (s.phase === "seek") { if (e.cancelable) e.preventDefault(); show() }
      else if (s.phase === "off") clearTimeout(timer)
    }
    const up = e => {
      clearTimeout(timer)
      const t = s && touchTarget(s, width(), v.duration)
      if (t) {
        // Ours: the page under it doesn't page, the Vault's swipe doesn't step, a tap doesn't toggle play.
        e.stopPropagation(); if (e.cancelable) e.preventDefault()
        if (s.phase === "seek") v.currentTime = t.to
      }
      s = null; setSeek(null)
    }
    const cancel = () => { clearTimeout(timer); s = null; setSeek(null) }
    const menu = e => { if (s && s.phase !== "wait" && s.phase !== "off") e.preventDefault() } // a held finger isn't a context menu
    v.addEventListener("touchstart", down, { passive: true })
    v.addEventListener("touchmove", move, { passive: false })
    v.addEventListener("touchend", up)
    v.addEventListener("touchcancel", cancel)
    v.addEventListener("contextmenu", menu)
    return () => {
      clearTimeout(timer)
      v.removeEventListener("touchstart", down); v.removeEventListener("touchmove", move)
      v.removeEventListener("touchend", up); v.removeEventListener("touchcancel", cancel); v.removeEventListener("contextmenu", menu)
    }
  }, [video, mode, isLive])

  const jump = by => { const v = el(); if (!v) return; v.currentTime = jumpTarget(v.currentTime, by, v.duration); poke() }
  const speed = () => { const v = el(); if (!v) return; v.playbackRate = nextSpeed(v.playbackRate || 1); poke() }

  // J / L jump, K (or space) plays and pauses: the page on screen only.
  useEffect(() => {
    if (!active || isLive) return
    const key = e => {
      const a = keyAction(e), v = el()
      if (!a || !v) return
      e.preventDefault()
      if (a === "back") jump(-JUMP)
      else if (a === "forward") jump(JUMP)
      else { v.paused ? v.play()?.catch?.(() => {}) : v.pause(); poke() }
    }
    document.addEventListener("keydown", key)
    return () => document.removeEventListener("keydown", key)
  }, [active, isLive, video])

  if (isLive) return <span class="vx-live" aria-label="Live"><span class="live-dot">●</span> LIVE</span>
  return (
    <>
      <div class={shown || seek ? "vx-bar" : "vx-bar vx-hidden"} role="group" aria-label="Video controls" onClick={e => e.stopPropagation()}>
        <button type="button" aria-label={`Back ${JUMP} seconds`} title={`Back ${JUMP} s (J)`} onClick={() => jump(-JUMP)}><Jump back /></button>
        <button type="button" class="vx-speed" aria-label={`Speed ${speedLabel(rate)}`} title="Speed" onClick={speed}>{speedLabel(rate)}</button>
        <button type="button" aria-label={`Forward ${JUMP} seconds`} title={`Forward ${JUMP} s (L)`} onClick={() => jump(JUMP)}><Jump /></button>
      </div>
      {seek && <span class="vx-seek" role="status">{signedClock(seek.offset)} / {clock(seek.to)}</span>}
    </>
  )
}
