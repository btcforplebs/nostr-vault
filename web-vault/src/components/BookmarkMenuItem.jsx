// The bookmark items in a note's ••• menu, in the iPhone's words (BookmarkMenuItem.swift; Android BookmarkAction.kt):
// bookmark it publicly or privately, move it between the two, or remove it. Each changes this one entry on your kind
// 10003 (net/bookmarks.js) and says how it went in a pill. Hidden for a read-only sign-in, which can't sign.
import { useEffect, useRef, useState } from "preact/hooks"
import { bookmarkSaving, bookmarksState, changeBookmark, loadBookmarks, onBookmarks } from "../net/bookmarks.js"
import { entryFor, menuState } from "../net/bookmark-entries.js"
import { CANNOT_OPEN, CANNOT_SEAL, CHANGE_DONE, MENU_ITEMS } from "../net/bookmark-edit.js"
import { showToast } from "./Toast.jsx"

const ICON = { add: "bookmark", makePublic: "bookmark", makePrivate: "lock", remove: "unmark", removePrivate: "unmark" }

/** Makes the change and shows the pill. Never names the note: it can be a private bookmark. -> true when nothing failed */
export async function bookmarkWithFeedback(ctx, entry, change, opts) {
  const show = (message, icon, tone) => showToast({ key: "bookmark", message, icon, tone })
  try {
    const done = await changeBookmark(ctx, entry, change, opts)
    show(done ? CHANGE_DONE[change] : "Already bookmarked privately", done ? ICON[change] : "lock")
    return true
  } catch (e) {
    const why = String(e?.message ?? e)
    show([CANNOT_OPEN, CANNOT_SEAL].includes(why) ? why : `Bookmark not saved: ${why.replace(/^Not saved[:.] */, "")}`, "warn", "error")
    return false
  }
}

/** `note`: the note's event, or `entry` (net/bookmark-entries.js) for a bookmark whose post isn't here. */
export function BookmarkMenuItem({ ctx, note, entry = entryFor(note), onDone }) {
  const [, bump] = useState(0)
  const [tapped, setTapped] = useState(null)
  const here = useRef(true)
  useEffect(() => {
    loadBookmarks(ctx).catch(() => {})
    const off = onBookmarks(() => bump(n => n + 1))
    return () => { here.current = false; off() }
  }, [])
  if (ctx.signer?.readOnly) return null
  const s = bookmarksState()
  if (s.pubkey !== ctx.session.pubkey || s.event === undefined) return <button type="button" role="menuitem" disabled>Bookmark…</button>
  const busy = bookmarkSaving(ctx, entry)
  const go = change => async () => {
    setTapped(change)
    const ok = await bookmarkWithFeedback(ctx, entry, change)
    if (!here.current) return
    setTapped(null)
    if (ok) onDone?.()
  }
  return MENU_ITEMS[menuState(s.event?.tags ?? [], s.privateSet, entry)].map(([label, change]) => (
    <button key={change} type="button" role="menuitem" disabled={busy} aria-busy={(busy && tapped === change) || undefined} onClick={go(change)}>
      {busy && tapped === change ? "Saving…" : label}
    </button>
  ))
}

/** A bookmark whose post no relay had: what it names, and the same items, so it can still be moved or removed. */
export function MissingBookmark({ ctx, entry, loading = false }) {
  const [open, setOpen] = useState(false)
  const ref = useRef(null)
  useEffect(() => {
    if (!open) return
    const away = e => { if (!ref.current?.contains(e.target)) setOpen(false) }
    const key = e => { if (e.key === "Escape") setOpen(false) }
    addEventListener("pointerdown", away); addEventListener("keydown", key)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", key) }
  }, [open])
  return (
    <div class="bookmark-missing">
      <div>
        <p class="muted small">{loading ? "Loading…" : "Not found on your relays"}</p>
        <p class="muted small bookmark-id">{entry.slice(2)}</p>
      </div>
      {!ctx.signer?.readOnly && <span class="more-wrap" ref={ref}>
        <button type="button" class="note-more" aria-label="More" title="More" aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen(!open)}>
          <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" aria-hidden="true"><path d="M5 12h.01M12 12h.01M19 12h.01" /></svg>
        </button>
        {open && <div class="more-menu" role="menu"><BookmarkMenuItem ctx={ctx} entry={entry} onDone={() => setOpen(false)} /></div>}
      </span>}
    </div>
  )
}
