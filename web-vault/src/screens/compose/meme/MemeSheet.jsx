// The composer's Meme button (the iPhone's MemePickerSheet.swift): pick a picture, either one of Imgflip's free top 100
// templates (fetched once a visit, filtered here) or a GIF from nostr.build's search, then write on it in the editor
// (MemeEditor.jsx). Attach hands the finished file back, and the composer uploads it like any picked photo.
import { useEffect, useRef, useState } from "preact/hooks"
import { filterTemplates, imgflipTop100, templateOfGif } from "./templates.js"
import { GifGrid } from "./GifGrid.jsx"
import { backCloses } from "../../../components/back-closes.js"
import { MemeEditor } from "./MemeEditor.jsx"
// Vite only: node tests load this file without a CSS loader.
if (import.meta.env) import("./meme.css")

/** `onAttach(file)`: the finished PNG or GIF; `onClose()`. */
export function MemeSheet({ onAttach, onClose }) {
  const ref = useRef(null)
  const [side, setSide] = useState("templates")
  const [template, setTemplate] = useState(null)
  const written = useRef(false) // captions in the editor (MemeEditor `onWritten`)
  const leaveEditor = () => { if (!written.current || globalThis.confirm("Go back without this meme? Your captions will be lost.")) { written.current = false; setTemplate(null) } }
  // The browser's Back, or a swipe, steps back inside the sheet, as its own button does: from the captions (asked first)
  // to the pictures, then to the note. Each one uses up the history entry, so another is added while the sheet stays.
  const back = useRef(null)
  back.current = () => (template ? leaveEditor() : onClose())
  const [entry, setEntry] = useState(0)
  useEffect(() => backCloses(() => { back.current(); setEntry(n => n + 1) }), [entry])
  useEffect(() => { const d = ref.current; if (d && !d.open) d.showModal?.(); return () => d?.open && d.close() }, [])
  return (
    <dialog ref={ref} class="mod-dialog meme-sheet" aria-label={template ? `Meme: ${template.name}` : "Make a meme"}
      onClose={onClose} onCancel={e => { e.preventDefault(); template ? leaveEditor() : onClose() }}
      onClick={e => { e.stopPropagation(); if (e.target === ref.current && !template) onClose() }}>
      <div class="mod-body">
        {template
          ? <MemeEditor template={template} onBack={leaveEditor} onAttach={onAttach} onWritten={yes => { written.current = yes }} />
          : <>
            <header class="compose-vault-head">
              <button type="button" class="small" onClick={onClose}>Cancel</button>
              <h3>Meme</h3>
              <span class="meme-head-space" />
            </header>
            <div class="meme-sides" role="tablist" aria-label="Where the picture comes from">
              {[["templates", "Templates"], ["gifs", "GIFs"]].map(([k, label]) => (
                <button key={k} type="button" role="tab" aria-selected={side === k} class={side === k ? "on" : ""} onClick={() => setSide(k)}>{label}</button>
              ))}
            </div>
            {side === "templates" ? <Templates onPick={setTemplate} /> : <GifGrid meme onPick={g => setTemplate(templateOfGif(g))} />}
          </>}
      </div>
    </dialog>
  )
}

function Templates({ onPick }) {
  const [all, setAll] = useState(null)
  const [err, setErr] = useState("")
  const [q, setQ] = useState("")
  const load = () => { setErr(""); imgflipTop100().then(setAll, e => setErr(String(e?.message ?? e))) }
  useEffect(load, [])
  const shown = all ? filterTemplates(all, q) : []
  return (
    <div class="gif-grid-wrap">
      <form class="meme-search" role="search" onSubmit={e => e.preventDefault()}>
        <input type="search" value={q} onInput={e => setQ(e.currentTarget.value)} placeholder="Search the top 100 memes" aria-label="Search meme templates" autoFocus />
      </form>
      <p class="muted small meme-credit">Templates from <a href="https://imgflip.com/memetemplates" target="_blank" rel="noopener noreferrer">Imgflip</a></p>
      <div class="meme-grid-scroll">
        {err && <p class="meme-message" role="alert">{err} <button type="button" class="small" onClick={load}>Try Again</button></p>}
        {!all && !err && <p class="meme-message muted" role="status">Loading templates…</p>}
        {all && !shown.length && <p class="meme-message muted">No templates match “{q.trim()}”.</p>}
        {shown.length > 0 && (
          <ul class="meme-grid" aria-label="Meme templates">
            {shown.map(t => (
              <li key={t.id}>
                <button type="button" class="meme-tile" style={{ aspectRatio: String(Math.min(2.5, Math.max(0.5, t.aspect))) }} onClick={() => onPick(t)} aria-label={t.name} title={t.name}>
                  <img src={t.thumb} alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer" />
                  <span class="meme-tile-name" aria-hidden="true">{t.name}</span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  )
}
