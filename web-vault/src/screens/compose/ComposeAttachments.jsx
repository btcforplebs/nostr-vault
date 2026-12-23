// The composer's media organizer (NV_MEDIA_UPLOADER_PLAN_2026_12_10 §2): one row of tiles under the text, in post order,
// each numbered. A video or a song plays in its tile, one at a time. Drag a tile along the row to reorder it (a mouse
// at once, a finger after a long press), or focus it and press Alt+←/→. ✕ removes it and stops an upload under way;
// a ring shows the upload, so you can keep typing, and Retry is there when it didn't go up.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { isAudio, isVideo } from "./media-kind.js"

/** A ring filling with `progress` (0..1); with none yet (waiting its turn, hashing, asking the signer) it spins. */
export function ProgressRing({ progress }) {
  const r = 15, c = 2 * Math.PI * r, known = typeof progress === "number"
  return (
    <svg class={known ? "compose-ring" : "compose-ring spinning"} viewBox="0 0 36 36" width="36" height="36" aria-hidden="true">
      <circle cx="18" cy="18" r={r} fill="none" stroke="rgb(255 255 255 / .25)" stroke-width="3.5" />
      <circle cx="18" cy="18" r={r} fill="none" stroke="#fff" stroke-width="3.5" stroke-linecap="round" transform="rotate(-90 18 18)"
        stroke-dasharray={c} stroke-dashoffset={known ? c * (1 - Math.max(0, Math.min(1, progress))) : c * 0.75} />
    </svg>
  )
}

export const kindOf = p => (isVideo(p) ? "Video" : isAudio(p) ? "Audio" : "Photo")
/** "0:07", "1:02:03". */
export const clock = s => {
  const t = Math.max(0, Math.floor(Number.isFinite(s) ? s : 0)), h = Math.floor(t / 3600), m = Math.floor(t / 60) % 60, sec = String(t % 60).padStart(2, "0")
  return h ? `${h}:${String(m).padStart(2, "0")}:${sec}` : `${m}:${sec}`
}
/** `list` with the item at `from` moved to `to`. */
export const moved = (list, from, to) => { const l = [...list]; l.splice(to, 0, ...l.splice(from, 1)); return l }

const LONG_PRESS_MS = 350, SLOP = 6
const reducedMotion = () => typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches

/** `photos`: the draft's, in post order; `onMove(id, to)`, `onRetry(id)`, `onRemove(id)`. `locked`: the note is
 *  going out, so its tiles stay as they are. */
export function ComposeAttachments({ photos, onMove, onRetry, onRemove, locked = false }) {
  const list = useRef(null)
  const players = useRef(new Map()) // id -> its <video>/<audio>, so starting one stops the other
  const [drag, setDrag] = useState(null) // { id, to, dx } while a tile is lifted
  const [said, setSaid] = useState("")
  const refocus = useRef(null)
  const pauseAll = except => { for (const [id, el] of players.current) if (id !== except && !el.paused) el.pause() }

  const order = drag ? moved(photos, photos.findIndex(p => p.id === drag.id), drag.to) : photos
  const move = (id, to, how) => {
    const from = photos.findIndex(p => p.id === id)
    if (from < 0 || to < 0 || to >= photos.length || to === from) return
    pauseAll()
    if (how === "key") refocus.current = id
    setSaid(`${kindOf(photos[from])} ${from + 1} moved to position ${to + 1}`)
    onMove(id, to)
  }

  // A focused tile moved with Alt+arrow keeps the focus (re-inserting it in the list can drop it).
  useEffect(() => {
    const id = refocus.current
    refocus.current = null
    if (id != null) list.current?.querySelector(`[data-id="${id}"]`)?.focus()
  }, [photos])

  // The others slide aside as a tile is dragged past them (FLIP: where each was, animated to where it is now).
  // Measured only while a tile is lifted and its spot changes, not on every keystroke's render (Tron #3476).
  const lefts = useRef(new Map())
  useLayoutEffect(() => {
    if (!drag) { lefts.current = new Map(); return }
    const now = new Map()
    for (const el of list.current?.children ?? []) now.set(el.dataset.id, el.offsetLeft)
    if (!reducedMotion()) {
      for (const el of list.current.children) {
        const was = lefts.current.get(el.dataset.id), is = now.get(el.dataset.id)
        if (el.dataset.id !== String(drag.id) && was != null && was !== is) el.animate?.([{ transform: `translateX(${was - is}px)` }, { transform: "none" }], { duration: 160, easing: "ease-out" })
      }
    }
    lefts.current = now
  }, [drag?.id, drag?.to])

  // Dragging: pointer events, so a mouse, a pen and a finger take one path. A finger has to hold still for a moment
  // first, so a sideways swipe still scrolls the row.
  const press = useRef(null)
  const onPointerDown = (e, id) => {
    if (locked || e.button !== 0 || photos.length < 2 || e.target.closest(".compose-photo-remove, .compose-photo-retry")) return
    const tile = e.currentTarget, ul = list.current
    const p = { id, pointer: e.pointerId, x0: e.clientX, y0: e.clientY, grab: e.clientX - tile.getBoundingClientRect().left, live: false, touch: e.pointerType === "touch" }
    press.current = p
    const lift = () => { p.live = true; pauseAll(); setDrag({ id, to: photos.findIndex(x => x.id === id), dx: 0 }) }
    if (p.touch) p.timer = setTimeout(lift, LONG_PRESS_MS)
    const at = clientX => {
      const first = ul.children[0], w = first.getBoundingClientRect().width, gap = parseFloat(getComputedStyle(ul).columnGap) || 0
      const left = clientX - p.grab - ul.getBoundingClientRect().left + ul.scrollLeft - (parseFloat(getComputedStyle(ul).paddingLeft) || 0)
      const to = Math.max(0, Math.min(photos.length - 1, Math.round(left / (w + gap))))
      return { to, dx: left - to * (w + gap) }
    }
    const moveTo = ev => {
      if (ev.pointerId !== p.pointer) return
      const far = Math.hypot(ev.clientX - p.x0, ev.clientY - p.y0) > SLOP
      if (!p.live) {
        if (!far) return
        if (p.touch) return end() // moved before the long press: it's a scroll
        lift()
      }
      setDrag({ id, ...at(ev.clientX) })
    }
    // While a tile is lifted by a finger, the row mustn't scroll under it.
    const hold = ev => { if (p.live) ev.preventDefault() }
    const swallowClick = ev => { ev.stopPropagation(); ev.preventDefault() }
    const end = ev => {
      clearTimeout(p.timer)
      removeEventListener("pointermove", moveTo); removeEventListener("pointerup", drop); removeEventListener("pointercancel", end)
      ul.removeEventListener("touchmove", hold)
      if (press.current === p) press.current = null
      if (p.live) {
        // The click that ends a drag doesn't also press Play.
        addEventListener("click", swallowClick, { capture: true, once: true })
        setTimeout(() => removeEventListener("click", swallowClick, { capture: true }), 0)
        if (ev?.type === "pointerup") move(id, at(ev.clientX).to, "drag")
        setDrag(null)
      }
    }
    const drop = ev => { if (ev.pointerId === p.pointer) end(ev) }
    p.end = end
    addEventListener("pointermove", moveTo); addEventListener("pointerup", drop); addEventListener("pointercancel", end)
    ul.addEventListener("touchmove", hold, { passive: false })
  }
  // The composer closed mid-press or mid-drag: every listener goes, and nothing moves on a gone composer (Tron #3476).
  useEffect(() => () => { const p = press.current; if (p) { p.live = false; p.end() } }, [])

  if (!photos.length) return null
  return (
    <>
      <ul ref={list} class={drag ? "compose-photos dragging" : "compose-photos"} aria-label="Attachments, in post order">
        {order.map((p, i) => (
          <Tile key={p.id} p={p} i={i} n={photos.length} lifted={drag?.id === p.id} dx={drag?.id === p.id ? drag.dx : 0}
            players={players} pauseAll={pauseAll} onPointerDown={e => onPointerDown(e, p.id)}
            onKeyDown={e => {
              if (!e.altKey || e.ctrlKey || e.metaKey || (e.key !== "ArrowLeft" && e.key !== "ArrowRight")) return
              e.preventDefault()
              move(p.id, i + (e.key === "ArrowLeft" ? -1 : 1), "key")
            }}
            onRetry={onRetry} onRemove={onRemove} locked={locked} />
        ))}
      </ul>
      <p class="sr-only" role="status" aria-live="polite">{said}</p>
    </>
  )
}

function Tile({ p, i, n, lifted, dx, players, pauseAll, onPointerDown, onKeyDown, onRetry, onRemove, locked }) {
  const kind = kindOf(p), name = `${kind.toLowerCase()} ${i + 1}`
  const going = p.status !== "done" && p.status !== "failed", failed = p.status === "failed"
  const pct = typeof p.progress === "number" ? Math.round(p.progress * 100) : null
  const playable = kind !== "Photo"
  const media = useRef(null)
  const [playing, setPlaying] = useState(false)
  const [time, setTime] = useState({ at: 0, of: 0 })

  useEffect(() => {
    const el = media.current
    if (!el) return
    players.current.set(p.id, el)
    // Removed, or the composer closed: it stops, it doesn't play on unseen.
    return () => { el.pause(); if (players.current.get(p.id) === el) players.current.delete(p.id) }
  }, [p.id, p.preview, kind])

  const toggle = () => {
    const el = media.current
    if (!el) return
    if (el.paused) { pauseAll(p.id); el.play().catch(() => {}) } else el.pause()
  }
  const status = failed ? "didn't upload" : going ? (pct == null ? "uploading" : `uploading, ${pct}%`) : null
  const events = {
    onPlay: () => { pauseAll(p.id); setPlaying(true) }, onPause: () => setPlaying(false), onEnded: () => setPlaying(false),
    onTimeUpdate: e => setTime({ at: e.currentTarget.currentTime, of: e.currentTarget.duration }),
    onLoadedMetadata: e => setTime({ at: e.currentTarget.currentTime, of: e.currentTarget.duration }),
  }
  const share = time.of > 0 ? Math.min(1, time.at / time.of) : 0

  return (
    <li data-id={p.id} tabIndex={0} class={`compose-photo ${p.status} kind-${kind.toLowerCase()}${lifted ? " lifted" : ""}${playing ? " playing" : ""}`}
      style={lifted ? { transform: `translateX(${dx}px) scale(1.04)` } : undefined}
      aria-label={`${kind} ${i + 1} of ${n}${status ? `, ${status}` : ""}`} aria-keyshortcuts={n > 1 ? "Alt+ArrowLeft Alt+ArrowRight" : undefined}
      aria-description={n > 1 ? "Alt+Left or Alt+Right moves it; drag to reorder" : undefined}
      onPointerDown={onPointerDown} onKeyDown={onKeyDown} onContextMenu={e => { if (lifted) e.preventDefault() }}>
      {kind === "Video" && <video ref={media} src={p.preview} poster={typeof p.image === "string" ? p.image : undefined} playsinline preload="metadata" draggable={false} aria-hidden="true" {...events} />}
      {kind === "Audio" && <>
        <audio ref={media} src={p.preview} preload="metadata" {...events} />
        <svg class="compose-wave" viewBox="0 0 48 24" aria-hidden="true" preserveAspectRatio="none">
          {[6, 12, 18, 10, 22, 14, 8, 16, 20, 9, 13, 5].map((h, k) => <rect key={k} x={k * 4 + 1} y={(24 - h) / 2} width="2" height={h} rx="1" />)}
        </svg>
      </>}
      {kind === "Photo" && <img src={p.preview} alt="" draggable={false} />}
      <span class="compose-photo-num" aria-hidden="true">{i + 1}</span>
      {going && <span class="compose-photo-ring"><ProgressRing progress={p.progress} /></span>}
      {playable && !failed && (
        <button type="button" class={going ? "compose-play mini" : "compose-play"} aria-pressed={playing} aria-label={`${playing ? "Pause" : "Play"} ${name}`} onClick={toggle}>
          {playing
            ? <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M7 5h3.5v14H7zM13.5 5H17v14h-3.5z" /></svg>
            : <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M8 5.5v13l11-6.5z" /></svg>}
        </button>
      )}
      {kind === "Audio" && !going && !failed && <span class="compose-photo-time" aria-hidden="true">{clock(playing || time.at ? time.at : time.of)}</span>}
      {playable && (playing || time.at > 0) && !going && <span class="compose-photo-bar" aria-hidden="true"><span style={{ width: `${share * 100}%` }} /></span>}
      {going && <span class="compose-photo-state" aria-hidden="true">{pct == null ? "Uploading…" : `${pct}%`}</span>}
      {failed && <span class="compose-photo-state" title={p.error}>Didn't upload</span>}
      {failed && p.file && <button type="button" class="compose-photo-retry" disabled={locked} onClick={() => onRetry(p.id)} aria-label={`Retry ${name}`}>Retry</button>}
      <button type="button" class="compose-photo-remove" disabled={locked} aria-label={going ? `Stop uploading and remove ${name}` : `Remove ${name}`} onClick={() => onRemove(p.id)}>
        <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" /></svg>
      </button>
    </li>
  )
}
