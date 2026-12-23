// The Web of Trust tab's Live button, always at the bottom left across from My Web (Logen 2026-12-23): a red dot and how
// many are streaming, a purple dot and how many HiveTalk rooms are on. Its list (WotLiveList.jsx) opens the stream or
// room. Nobody live: it stays, quiet, and a tap says so. The web twin of Apple Views/TrustWeb/WotLiveButton.swift and
// Android WotLiveButton.kt.
import { useLayoutEffect, useRef, useState } from "preact/hooks"
import { emptyLine } from "../net/wot-live-sessions.js"
import { WotLiveList } from "./WotLiveList.jsx"

/** Short of room (a small phone, large text, 100+ live) the word goes first, then the type gets tighter, and last the
 *  button moves up a row. A number never wraps or is cut (styles/wot-live.css [data-fit]). */
export const FITS = ["word", "bare", "tight", "above"]
const GAP = 10

/** The first of FITS whose width fits in `room`. `widthOf(fit)`: how wide the button is at that fit. */
export const pickFit = (room, widthOf) => FITS.find(f => f === "above" || widthOf(f) <= room)

/** `card`: a trust card is open (it takes My Web away, so the room is measured again). `live`: { sessions, looked } (net/wot-live.js). `onNobody(line)`: a tap with nobody live. `load(pk)`: whether the
 *  list may fetch their picture. */
export function WotLiveButton({ live, card, onNobody, load }) {
  const { sessions, looked } = live
  const [open, setOpen] = useState(false)
  const button = useRef(null)
  const streams = sessions.filter(s => s.kind === "stream").length, rooms = sessions.length - streams
  // Before the browser paints, and again whenever the page or either button changes size.
  useLayoutEffect(() => {
    const el = button.current, screen = el.parentElement
    const fit = () => {
      const other = screen.querySelector(".wot-myweb-button")?.getBoundingClientRect(), edge = other?.left ?? screen.getBoundingClientRect().right
      const widthOf = f => { el.dataset.fit = f; return Math.ceil(el.getBoundingClientRect().width) }
      el.dataset.fit = pickFit(edge - GAP - el.getBoundingClientRect().left, widthOf)
    }
    fit()
    const ro = new ResizeObserver(fit), beside = screen.querySelector(".wot-myweb-button")
    ro.observe(screen); ro.observe(el); if (beside) ro.observe(beside)
    return () => ro.disconnect()
  }, [streams, rooms, card])
  const spoken = [streams && (streams === 1 ? "1 stream" : `${streams.toLocaleString()} streams`), rooms && (rooms === 1 ? "1 room" : `${rooms.toLocaleString()} rooms`)].filter(Boolean).join(", ") || emptyLine(looked)
  const close = () => { setOpen(false); button.current?.focus() }
  return (
    <>
      <button ref={button} type="button" class={sessions.length ? "wot-live-button" : "wot-live-button nobody"} aria-label={`Live now, ${spoken}`} title="Live now"
        aria-haspopup={sessions.length ? "dialog" : undefined} onClick={() => (sessions.length ? setOpen(true) : onNobody(emptyLine(looked)))}>
        {!sessions.length && <AntennaIcon />}
        {streams > 0 && <span class="wot-live-count"><i class="stream" />{streams.toLocaleString()}</span>}
        {rooms > 0 && <span class="wot-live-count"><i class="room" />{rooms.toLocaleString()}</span>}
        <span class="wot-live-word">Live</span>
      </button>
      {open && <WotLiveList live={live} load={load} onClose={close} />}
    </>
  )
}

/** SF Symbol dot.radiowaves.left.and.right. */
const AntennaIcon = () => (
  <svg viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true">
    <circle cx="12" cy="12" r="1.6" fill="currentColor" /><path d="M8.2 8.2a5.4 5.4 0 0 0 0 7.6M15.8 8.2a5.4 5.4 0 0 1 0 7.6M5 5a9.9 9.9 0 0 0 0 14M19 5a9.9 9.9 0 0 1 0 14" />
  </svg>
)
