// Landing on the Vault list's line a notification was about: the Vault screen (VaultScreen.jsx) on the phone layout,
// and the Reader's Vault source (napplet/ReaderVaultSource.jsx) on the desktop one, each with its own `show`.
import { useEffect, useRef, useState } from "preact/hooks"
import { lineFocus, openHref, LINE_WAIT_MS } from "../net/notify-show.js"

const LIT_MS = 3000 // how long the landed line stays outlined, as on the phones
/**
 * A notification click's line (net/notify-show.js lineLanding: "#/vault/activity?line=<id>"; Apple #3215, Android
 * #3332): the Vault list scrolls to it and outlines it, and it alone loses its "new" dot; a tap on it opens the note.
 * No such line within LINE_WAIT_MS: where the click went before (its `then`). `show(id)`: brings the drawn line into
 * view, false while it isn't there to show yet. -> { lit: the outlined line's id or "", landed: Set of ids landed on
 * this visit }
 */
export function useLineFocus({ mode, items, loaded, shown, pick, reveal, setSearching, show }) {
  const [want, setWant] = useState(null)
  const [lit, setLit] = useState("")
  const landed = useRef(new Set())
  useEffect(() => {
    const read = () => {
      const f = lineFocus(location.hash)
      if (!f) return
      // Taken once: the address is the Vault list's own again, so Back or a reload doesn't land a second time.
      try { history.replaceState(history.state, "", "#/vault/activity") } catch {}
      setSearching(false); pick("activity"); setWant(f)
    }
    read(); addEventListener("hashchange", read); return () => removeEventListener("hashchange", read)
  }, [])
  useEffect(() => {
    if (!want) return
    const t = setTimeout(() => { setWant(null); openHref(want.then) }, LINE_WAIT_MS)
    return () => clearTimeout(t)
  }, [want])
  useEffect(() => {
    if (!want || !loaded || mode !== "activity") return
    const i = items.findIndex(r => r.id === want.line)
    if (i < 0) return
    if (i >= shown) { reveal(i + 1); return } // drawn on the next render
    if (!show(want.line)) return
    landed.current.add(want.line); setLit(want.line); setWant(null)
  }, [want, items, loaded, mode, shown])
  useEffect(() => { if (!lit) return; const t = setTimeout(() => setLit(""), LIT_MS); return () => clearTimeout(t) }, [lit])
  return { lit, landed: landed.current }
}
