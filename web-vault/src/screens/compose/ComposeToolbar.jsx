// The composer's media bar, four buttons as on the iPhone (Views/Compose/ComposeView+Chrome.swift, #3956): Photo or
// video (one picker: your Vault first, "From this device…" in it, Logen 2026-11-28), Magic paste (the clipboard's
// photos, GIFs and videos), GIF (nostr.build's search; the GIF goes in as its own link) and Meme (write on a template
// or a GIF, meme/MemeSheet.jsx; the finished file uploads like a picked photo). The GIF and Meme sheets load on first
// use, so the composer's own chunk doesn't carry them.
import { useState } from "preact/hooks"
import { SheetFailed, lazyScreen } from "../lazy.jsx"
import { pastedMedia } from "./magic-paste.js"
import { gifAttachment } from "./meme/gif-search.js"

const MemeSheet = lazyScreen("MemeSheet", () => import("./meme/MemeSheet.jsx"), { fallback: () => null, failed: SheetFailed })
const GifPicker = lazyScreen("GifPicker", () => import("./meme/GifPicker.jsx"), { fallback: () => null, failed: SheetFailed })

const icon = { width: 16, height: 16, fill: "none", stroke: "currentColor", "stroke-width": 2, "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true" }

/** `full`: the note can take no more; `off`: posting or busy. `onPhoto()`, `addFiles(files)`, `addReady(attachmentsFn)`
 *  (already-up attachments, made from the next ids), `onError(text)`, `onDone()` (a sheet closed: focus back). */
export function ComposeToolbar({ full, off, onPhoto, addFiles, addReady, onError, onDone }) {
  const [sheet, setSheet] = useState(null) // "gif" | "meme"
  const [pasting, setPasting] = useState(false)
  const close = () => { setSheet(null); onDone?.() }
  const notLoaded = why => { close(); onError(why) }
  const paste = async () => {
    setPasting(true)
    try { addFiles(await pastedMedia()) } catch (e) { onError(String(e?.message ?? e)) } finally { setPasting(false) }
  }
  return (
    <>
      <button type="button" class="small compose-add-photo" disabled={full || off} onClick={onPhoto} aria-label="Photo or video" title="Photo or video">
        <svg viewBox="0 0 24 24" {...icon}><rect x="3" y="5" width="18" height="14" rx="2.5" /><circle cx="9" cy="10" r="1.6" /><path d="M21 16l-5-5-8 8" /></svg>
        <span class="compose-add-photo-label">Photo or video</span>
      </button>
      <button type="button" class="small compose-tool" disabled={full || off || pasting} onClick={paste} aria-label="Magic paste" title="Paste photos, GIFs or videos you copied">
        <svg viewBox="0 0 24 24" {...icon}><rect x="6" y="4" width="12" height="17" rx="2" /><path d="M9.5 4V3h5v1" /><path d="M12 9.5l.9 1.9 2 .3-1.5 1.4.4 2-1.8-1-1.8 1 .4-2-1.5-1.4 2-.3z" /></svg>
      </button>
      <button type="button" class="small compose-tool compose-gif" disabled={full || off} onClick={() => setSheet("gif")} aria-label="GIF" title="Search GIFs from nostr.build">
        <span aria-hidden="true">GIF</span>
      </button>
      <button type="button" class="small compose-tool" disabled={full || off} onClick={() => setSheet("meme")} aria-label="Meme" title="Make a meme"
        aria-description="Write text on a meme template or a GIF and attach it">
        <svg viewBox="0 0 24 24" {...icon}><rect x="3" y="3" width="18" height="13" rx="2" /><path d="M8 7.5h8M9.5 11h5" /><path d="M6 20h12" /></svg>
      </button>
      {sheet === "gif" && <GifPicker onFailed={notLoaded} onClose={close} onPick={g => { close(); addReady(id => [gifAttachment(g, id())]) }} />}
      {sheet === "meme" && <MemeSheet onFailed={notLoaded} onClose={close} onAttach={file => { close(); addFiles([file]) }} />}
    </>
  )
}
