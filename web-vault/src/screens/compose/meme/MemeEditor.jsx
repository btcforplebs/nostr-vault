// Writes captions on a meme picture (the iPhone's MemeEditorView.swift, plus v2's moving GIFs). The picture and the
// captions are drawn on one canvas with the same code the export uses (meme-render.js), and each box has a see-through
// handle over it: drag it to move, pull its corner to resize, click it to type. Arrow keys move a focused box (Shift
// for bigger steps), + and − resize it. On a GIF, a scrubber plays it, and each box has its own Show from / Show to
// range, so a caption can come in partway through. Attach makes a PNG (a still) or an animated GIF and hands it back.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { frameAt, frameStarts, hasText, moved, newBox, ranged, scaled, seconds, showsAt, startingBoxes } from "./meme-model.js"
import { drawCaption, drawFrame, exportGif, exportPng, loadFont, loadPicture } from "./meme-render.js"

const STEP = 0.02
let measurer = null
/** A box's caption height in CSS px, for its handle (measured, not drawn). */
function captionHeight(b, w, h) {
  measurer ??= document.createElement("canvas").getContext("2d")
  return drawCaption(measurer, b, w, h, { placeholder: "TAP TO TYPE", draw: false })
}

/** `template` (templates.js), `onBack()`, `onAttach(file)`, `onWritten(yes)`: whether there are captions to lose. */
export function MemeEditor({ template, onBack, onAttach, onWritten = () => {} }) {
  const [pic, setPic] = useState(null)
  const [err, setErr] = useState("")
  const [boxes, setBoxes] = useState([])
  const [sel, setSel] = useState(null)
  const [busy, setBusy] = useState(false)
  const [t, setT] = useState(0) // where the GIF is, 0..1 of its run
  const [playing, setPlaying] = useState(true)
  const [size, setSize] = useState({ w: 0, h: 0 })
  const stage = useRef(null), canvas = useRef(null), field = useRef(null)
  const timing = useRef({ starts: [0], total: 1 })

  const load = () => {
    setErr(""); setPic(null)
    const c = new AbortController()
    Promise.all([loadPicture(template, { signal: c.signal }), loadFont()]).then(([p]) => {
      timing.current = frameStarts(p.frames.map(f => f.delay || 1))
      setPic(p)
      setBoxes(b => (b.length ? b : startingBoxes(Math.min(3, template.boxes))))
    }, e => { if (!c.signal.aborted) setErr(String(e?.message ?? "Couldn't load that picture. Try again.")) })
    return () => c.abort()
  }
  useEffect(load, [template.id])
  useEffect(() => { if (!sel && boxes.length) setSel(boxes[0].id) }, [boxes.length])

  // The picture fitted into the stage.
  useLayoutEffect(() => {
    const el = stage.current
    if (!el || !pic) return
    const fit = () => {
      const W = el.clientWidth, H = el.clientHeight, r = pic.width / pic.height
      setSize(W / H > r ? { w: Math.round(H * r), h: H } : { w: W, h: Math.round(W / r) })
    }
    fit()
    const ro = typeof ResizeObserver === "function" ? new ResizeObserver(fit) : null
    ro?.observe(el)
    return () => ro?.disconnect()
  }, [pic])

  // Playing: time moves on in real time, looping.
  useEffect(() => {
    if (!pic?.animated || !playing) return
    let raf = 0, last = performance.now()
    const tick = now => {
      setT(x => (x + (now - last) / timing.current.total) % 1)
      last = now
      raf = requestAnimationFrame(tick)
    }
    raf = requestAnimationFrame(tick)
    return () => cancelAnimationFrame(raf)
  }, [pic, playing])

  // Draw: the frame showing at `t`, and every box that shows then (an empty one shows its "TAP TO TYPE").
  const dpr = typeof devicePixelRatio === "number" ? Math.min(3, devicePixelRatio) : 1
  const W = Math.round(size.w * dpr), H = Math.round(size.h * dpr)
  const f = pic ? frameAt(timing.current.starts, t) : 0
  useLayoutEffect(() => {
    const c = canvas.current
    if (!c || !pic || !W) return
    if (c.width !== W) c.width = W
    if (c.height !== H) c.height = H
    const ctx = c.getContext("2d")
    ctx.clearRect(0, 0, W, H)
    drawFrame(ctx, pic, pic.animated ? f : 0, W, H)
    for (const b of boxes) {
      const on = !pic.animated || showsAt(b, t)
      if (on) drawCaption(ctx, b, W, H, { placeholder: "TAP TO TYPE" })
    }
  })

  const box = boxes.find(b => b.id === sel)
  const change = (id, fn) => setBoxes(list => list.map(b => (b.id === id ? fn(b) : b)))
  const add = () => {
    const y = boxes.length ? Math.min(0.9, boxes[boxes.length - 1].cy + 0.15) : 0.5
    const b = { ...newBox(0.5, y), ...(pic?.animated ? { from: 0, to: 1 } : {}) }
    setBoxes(list => [...list, b]); setSel(b.id)
    requestAnimationFrame(() => field.current?.focus())
  }
  const remove = () => { if (!box) return; setBoxes(list => list.filter(b => b.id !== box.id)); setSel(null) }

  // Dragging a box or its corner: pointer events, measured against the picture.
  const drag = (e, b, mode) => {
    if (e.button !== 0) return
    e.preventDefault(); e.stopPropagation()
    setSel(b.id)
    const x0 = e.clientX, y0 = e.clientY, start = b, half = Math.max(1, (b.width * size.w) / 2)
    const el = e.currentTarget
    el.setPointerCapture?.(e.pointerId)
    let movedAny = false
    const move = ev => {
      const dx = ev.clientX - x0, dy = ev.clientY - y0
      if (Math.hypot(dx, dy) > 3) movedAny = true
      if (mode === "move") change(b.id, x => moved(x, start.cx + dx / size.w, start.cy + dy / size.h))
      else change(b.id, x => scaled(x, (half + (dx + dy) / 2) / half, start))
    }
    const up = () => {
      el.removeEventListener("pointermove", move); el.removeEventListener("pointerup", up); el.removeEventListener("pointercancel", up)
      if (!movedAny && mode === "move") field.current?.focus()
    }
    el.addEventListener("pointermove", move); el.addEventListener("pointerup", up); el.addEventListener("pointercancel", up)
  }
  const keys = (e, b) => {
    const s = e.shiftKey ? STEP * 4 : STEP
    const by = { ArrowLeft: [-s, 0], ArrowRight: [s, 0], ArrowUp: [0, -s], ArrowDown: [0, s] }[e.key]
    if (by) { e.preventDefault(); change(b.id, x => moved(x, x.cx + by[0], x.cy + by[1])) }
    else if (e.key === "+" || e.key === "=") { e.preventDefault(); change(b.id, x => scaled(x, 1.1)) }
    else if (e.key === "-" || e.key === "_") { e.preventDefault(); change(b.id, x => scaled(x, 0.9)) }
    else if (e.key === "Enter") { e.preventDefault(); field.current?.focus() }
    else if (e.key === "Delete" || e.key === "Backspace") { e.preventDefault(); remove() }
  }

  useEffect(() => { onWritten(hasText(boxes)) }, [boxes])
  // Left while the picture was being made: it isn't attached any more.
  const here = useRef(true)
  useEffect(() => { here.current = true; return () => { here.current = false } }, [])
  const attach = async () => {
    if (!pic || busy) return
    setBusy(true); setErr(""); setPlaying(false)
    try { const made = await (pic.animated ? exportGif(pic, boxes) : exportPng(pic, boxes)); if (here.current) onAttach(made) }
    catch (e) { setErr(String(e?.message ?? "Couldn't make the picture. Try again.")) }
    finally { setBusy(false) }
  }

  const total = timing.current.total
  return (
    <div class="meme-editor">
      <header class="compose-vault-head">
        <button type="button" class="small" onClick={onBack} disabled={busy}>Back</button>
        <h3 class="meme-title" title={template.name}>{template.name}</h3>
        <button type="button" class="small primary" onClick={attach} disabled={!pic || busy || !hasText(boxes)}>{busy ? (pic?.animated ? "Making GIF…" : "Making…") : "Attach"}</button>
      </header>
      <div class="meme-stage" ref={stage}>
        {!pic && !err && <p class="meme-message muted" role="status">Loading the picture…</p>}
        {!pic && err && <p class="meme-message" role="alert">{err} <button type="button" class="small" onClick={load}>Try Again</button></p>}
        {pic && size.w > 0 && (
          <div class="meme-canvas" style={{ width: `${size.w}px`, height: `${size.h}px` }} onPointerDown={e => { if (e.target === e.currentTarget || e.target.tagName === "CANVAS") setSel(null) }}>
            <canvas ref={canvas} style={{ width: `${size.w}px`, height: `${size.h}px` }} role="img" aria-label={template.name} />
            {boxes.map(b => {
              const h = Math.max(44, captionHeight(b, size.w, size.h) + 8), w = b.width * size.w
              const hidden = pic.animated && !showsAt(b, t)
              return (
                <div key={b.id} class={`meme-box${b.id === sel ? " on" : ""}${hidden ? " hidden-now" : ""}`} tabIndex={0} role="button"
                  style={{ left: `${b.cx * size.w - w / 2}px`, top: `${b.cy * size.h - h / 2}px`, width: `${w}px`, height: `${h}px` }}
                  aria-label={b.text.trim() ? `Text box: ${b.text}` : "Empty text box"} aria-pressed={b.id === sel}
                  aria-description="Arrow keys move it, plus and minus resize it, Enter types in it"
                  onPointerDown={e => drag(e, b, "move")} onFocus={() => setSel(b.id)} onKeyDown={e => keys(e, b)}>
                  {b.id === sel && <span class="meme-corner" aria-hidden="true" onPointerDown={e => drag(e, b, "size")} />}
                </div>
              )
            })}
          </div>
        )}
      </div>
      {pic?.animated && (
        <div class="meme-scrub">
          <button type="button" class="small meme-play" onClick={() => setPlaying(p => !p)} aria-pressed={playing} aria-label={playing ? "Pause" : "Play"}>
            {playing ? <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M7 5h3.5v14H7zM13.5 5H17v14h-3.5z" /></svg>
              : <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M8 5.5v13l11-6.5z" /></svg>}
          </button>
          <div class="meme-track">
            {box && <span class="meme-band" style={{ left: `${box.from * 100}%`, width: `${(box.to - box.from) * 100}%` }} aria-hidden="true" />}
            <input type="range" min="0" max="1" step="0.001" value={t} aria-label="Where in the GIF" aria-valuetext={`${seconds(t * total)} of ${seconds(total)}`}
              onInput={e => { setPlaying(false); setT(Number(e.currentTarget.value)) }} />
          </div>
          <span class="muted small meme-time">{seconds(t * total)} / {seconds(total)}</span>
        </div>
      )}
      {pic?.animated && box && (
        <div class="meme-range">
          <span class="small">Show this text</span>
          <button type="button" class="small" onClick={() => change(box.id, b => ranged(b, "from", t))}>From here</button>
          <button type="button" class="small" onClick={() => change(box.id, b => ranged(b, "to", t))}>To here</button>
          <button type="button" class="small" disabled={box.from === 0 && box.to === 1} onClick={() => change(box.id, b => ({ ...b, from: 0, to: 1 }))}>Whole GIF</button>
          <span class="muted small">{seconds(box.from * total)} – {seconds(box.to * total)}</span>
        </div>
      )}
      <div class="meme-controls">
        {box && (
          <div class="meme-text-row">
            <textarea ref={field} rows={1} value={box.text} placeholder="Type your caption" aria-label="Caption"
              onInput={e => { const v = e.currentTarget.value; change(box.id, b => ({ ...b, text: v })) }} />
            <button type="button" class="small danger" onClick={remove} aria-label="Delete this text box">Delete</button>
          </div>
        )}
        <div class="meme-text-row">
          <button type="button" class="small" onClick={add} disabled={!pic}>+ Add Text</button>
          <span class="muted small">{busy ? (pic?.animated ? "Making your GIF…" : "Making your picture…") : box ? "Drag to move · pull the corner to resize" : "Click a box to type"}</span>
        </div>
        {pic && err && <p class="error small" role="alert">{err}</p>}
      </div>
    </div>
  )
}
