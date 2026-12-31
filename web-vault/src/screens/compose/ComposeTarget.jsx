// The note being replied to or quoted, above the composer in Edit and in Preview. Folded to two lines so the editor
// keeps its room; a click anywhere on it opens the whole note (paragraphs, photos small), and the arrow at its top
// right folds it again. The arrow shows only when the fold hides something. The twin of the iPhone and Mac
// ComposerAnsweredNote (#4547): the fold moves on the motion engine's spring, and Reduce Motion just swaps it.
// A quoted stream, song, listing or article keeps its whole card, which is what it is.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { AuthorName } from "../../components/NoteCard.jsx"
import { NoteText } from "../../components/NoteText.jsx"
import { Avatar } from "../../components/Avatar.jsx"
import { move, stopMove } from "../../components/motion.js"

/** The text of the note being replied to, without its media links and nostr: references, on one line. */
export const replySnippet = content => content.replace(/https?:\/\/\S+|nostr:\S+/g, " ").replace(/\s+/g, " ").trim()

/** Notes that fold: a plain note or comment. Anything else quoted keeps its card. */
export const foldsNote = (mode, note) => mode === "reply" || note.kind === 1 || note.kind === 1111

/** Does opening show more than the folded snippet: media, references, or line breaks the snippet squeezed out. */
export const hidesMore = content => replySnippet(content) !== content.trim()

export function ComposeTarget({ mode, note }) {
  const label = mode === "reply" ? "Replying to" : "Quoting"
  if (!foldsNote(mode, note)) {
    return (
      <div class="compose-target">
        <div class="compose-label">{label} <AuthorName pubkey={note.pubkey} /></div>
        <NoteText content={note.content} />
      </div>
    )
  }
  return <AnsweredNote label={label} note={note} />
}

function AnsweredNote({ label, note }) {
  const [open, setOpen] = useState(false)
  const [clipped, setClipped] = useState(false) // the two folded lines cut the text off
  const box = useRef(null), snippetEl = useRef(null), from = useRef(null)
  const snippet = replySnippet(note.content)
  const canOpen = clipped || hidesMore(note.content)

  // Measured folded, and again when the width changes.
  useLayoutEffect(() => {
    const el = snippetEl.current
    if (!el) return
    const measure = () => setClipped(el.scrollHeight > el.clientHeight + 1)
    measure()
    const ro = globalThis.ResizeObserver && new ResizeObserver(measure)
    ro?.observe(el)
    return () => ro?.disconnect()
  }, [snippet, open])

  // The fold moves from the height it had to the height it has now.
  useLayoutEffect(() => {
    const el = box.current, h0 = from.current
    from.current = null
    if (!el?.getBoundingClientRect || h0 == null) return
    el.style.height = ""
    const h1 = el.getBoundingClientRect().height
    if (Math.abs(h1 - h0) < 1) return
    el.style.overflow = "hidden"
    move(el, left => { el.style.height = `${h1 + (h0 - h1) * left}px` }, { onEnd: () => { el.style.height = ""; el.style.overflow = "" } })
  }, [open])
  useEffect(() => () => box.current && stopMove(box.current), [])

  const toggle = e => {
    e?.stopPropagation()
    from.current = box.current?.getBoundingClientRect?.().height ?? null
    setOpen(o => !o)
  }

  // A click anywhere opens it; folding is the arrow's job, so selecting text in the open note doesn't snap it shut.
  const folded = !open && canOpen
  return (
    <div ref={box} class={`compose-target compose-replying compose-answered${open ? " open" : ""}${folded ? " can-open" : ""}`}
      onClick={folded ? toggle : undefined}>
      <Avatar pubkey={note.pubkey} size={32} />
      <div class="compose-replying-text">
        <div class="compose-label">{label} <AuthorName pubkey={note.pubkey} /></div>
        {open
          ? <div class="compose-answered-full"><NoteText content={note.content} /></div>
          : snippet && <p ref={snippetEl} class="compose-replying-snippet">{snippet}</p>}
      </div>
      {(canOpen || open) && (
        <button type="button" class="compose-answered-fold" onClick={toggle} aria-expanded={open}
          aria-label={open ? "Fold the post" : "Show the whole post"} title={open ? "Fold the post" : "Show the whole post"}>
          <svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="3"
            stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
            <path d={open ? "M6 15l6-6 6 6" : "M6 9l6 6 6-6"} />
          </svg>
        </button>
      )}
    </div>
  )
}
