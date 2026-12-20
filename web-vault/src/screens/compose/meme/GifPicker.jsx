// The composer's GIF button: pick one from nostr.build's search and it goes in the note as its own link (it is already
// hosted, so nothing uploads), with an imeta tag (gif-search.js gifAttachment).
import { useEffect, useRef } from "preact/hooks"
import { GifGrid } from "./GifGrid.jsx"
// Vite only: node tests load this file without a CSS loader.
if (import.meta.env) import("./meme.css")

/** `onPick(gif)`, `onClose()`. */
export function GifPicker({ onPick, onClose }) {
  const ref = useRef(null)
  useEffect(() => { const d = ref.current; if (d && !d.open) d.showModal?.(); return () => d?.open && d.close() }, [])
  return (
    <dialog ref={ref} class="mod-dialog meme-sheet" aria-label="Add a GIF" onClose={onClose}
      onCancel={e => { e.preventDefault(); onClose() }} onClick={e => { e.stopPropagation(); if (e.target === ref.current) onClose() }}>
      <div class="mod-body">
        <header class="compose-vault-head">
          <button type="button" class="small" onClick={onClose}>Cancel</button>
          <h3>GIF</h3>
          <span class="meme-head-space" />
        </header>
        <GifGrid onPick={onPick} />
      </div>
    </dialog>
  )
}
