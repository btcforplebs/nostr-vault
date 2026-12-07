// A Nostr song's Share menu (Apple NostrSongShareItems #3221, Android twin): Post about this (opens the composer with
// "Title by Artist" and the song's nostr:naddr, posted only when you press Post), Share (the system sheet, else
// copies), Copy link (nostrvault.app/thread/<naddr>) and Copy naddr. On song rows, quoted song cards and Now Playing.
import { useEffect, useRef, useState } from "preact/hooks"
import { actionContext } from "../net/actions.js"
import { composeWith } from "../screens/compose/compose-seed.js"
import { copyLink, shareLink } from "./share.js"
import { songLink, songNaddr, songNoteText } from "./song-share.js"

const SHARE = "M12 3v12M7 8l5-5 5 5M5 13v6a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-6"

/** `address`: kind:pubkey:d. `onPost` runs before the composer opens (Now Playing closes itself). `up`: the menu
 *  opens above the button. */
export function SongShareMenu({ address, title, artist, onPost, up = false, label = false }) {
  const [open, setOpen] = useState(false)
  const [toast, setToast] = useState("")
  const box = useRef(null)
  useEffect(() => {
    if (!open) return
    const away = e => { if (!box.current?.contains(e.target)) setOpen(false) }
    const esc = e => { if (e.key === "Escape") setOpen(false) }
    addEventListener("pointerdown", away); addEventListener("keydown", esc)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", esc) }
  }, [open])
  const ctx = actionContext()
  const naddr = songNaddr(address, ctx?.account?.relays?.write ?? [])
  if (!naddr) return null
  const link = songLink(naddr)
  const readOnly = !ctx?.signer || ctx.signer.readOnly
  const say = t => { setToast(t); setTimeout(() => setToast(""), 1800) }
  const pick = f => async e => { e.stopPropagation(); setOpen(false); await f() }
  const how = (r, copied) => ({ copied, shared: "", cancelled: "", failed: "Couldn't copy it" }[r] ?? "")
  return (
    <span class="song-share" ref={box} onClick={e => e.stopPropagation()}>
      <button type="button" class={label ? "small" : "icon song-share-btn"} aria-label={`Share ${title}`} title="Share"
        aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen(o => !o)}>
        <svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><path d={SHARE} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" /></svg>
        {label && " Share"}
      </button>
      {open && (
        <span class={`song-share-menu${up ? " up" : ""}`} role="menu">
          {!readOnly && <button type="button" role="menuitem" onClick={pick(() => { onPost?.(); composeWith(songNoteText({ title, artist, naddr })) })}>Post about this</button>}
          <button type="button" role="menuitem" onClick={pick(async () => say(how(await shareLink(link, title), "Link copied")))}>Share</button>
          <button type="button" role="menuitem" onClick={pick(async () => say(how(await copyLink(link), "Link copied")))}>Copy link</button>
          <button type="button" role="menuitem" onClick={pick(async () => say(how(await copyLink(`nostr:${naddr}`), "naddr copied")))}>Copy naddr</button>
        </span>
      )}
      {toast && <span class="song-share-toast" role="status">{toast}</span>}
    </span>
  )
}
