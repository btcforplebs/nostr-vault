// The note a reply answers, above it in the feed, as on the iPhone (FeedNoteRow+Layout "Parent Note Preview"): the
// parent's avatar with a thread line down to the reply, its name, time, two lines of text and its first photo. A
// click opens the parent's thread. Placeholder while it loads; after 12 s with nothing, "Could not load original
// note" and Retry. Read from Haven /feed, then the relays (the e tag's hint too); `memoryOnly` writes nothing.
import { useContext, useEffect, useState } from "preact/hooks"
import { MutedOpen } from "./muted-open.js"
import { AvatarMenu } from "./AuthorQuickMenu.jsx"
import { AuthorName } from "./NoteCard.jsx"
import { Badges } from "./Badges.jsx"
import { useBlocked, useQuote } from "./QuotedNote.jsx"
import { HiddenPost, useHidden } from "./HiddenPost.jsx"
import { hiddenWhy } from "../net/blocks.js"
import { ago } from "./time.js"
import { plainText } from "./CondensedNote.jsx"
import { mediaType, mediaUrls } from "../net/media.js"
import { HeldMedia } from "./HeldMedia.jsx"
import { imageItem } from "../net/note-media.js"
import { MediaImage } from "./MediaImage.jsx"
import { fetchQuote, forgetQuote, quoteSource } from "../net/quotes.js"

export const PARENT_TIMEOUT_MS = 12_000

/** The quote request for a reply's parent; author: their write relays on a miss (quotes.js). */
export const parentQuote = (id, relays = [], author) => ({ type: "note", id, relays, ...(author ? { author } : {}) })

export function ParentPreview({ id, relays = [], author, memoryOnly = false, trusted }) {
  const q = parentQuote(id, relays, author)
  const ev = useQuote(q, memoryOnly)
  const [late, setLate] = useState(false)
  const [tries, setTries] = useState(0)
  useEffect(() => {
    setLate(false)
    const t = setTimeout(() => setLate(true), PARENT_TIMEOUT_MS)
    return () => clearTimeout(t)
  }, [id, tries])
  const retry = e => {
    e.stopPropagation()
    forgetQuote(id)
    const src = quoteSource()
    if (src) fetchQuote(q, { ...src, save: !memoryOnly }).catch(() => {})
    setTries(tries + 1)
  }
  // The parent is fetched for the card, so the feed's filter never saw it: a muted one is a line with Show, a blocked
  // person's a line without (muted-words check 12-07 §3A).
  const [why, show] = useHidden(hiddenWhy(ev, useBlocked()))
  const opened = useContext(MutedOpen) // a thread opened with Show
  if (why && !(opened && why === "word")) return <HiddenPost why={why} onShow={show} class="parent-hidden" />
  // A comment's parent may be a comment too (NIP-22 threads under a note).
  if (ev?.kind === 1 || ev?.kind === 1111) return <ParentCard ev={ev} trusted={trusted} />

  if (ev === null || late) {
    return (
      <div class="parent-failed">
        <svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M12 3 2 20h20zM12 10v4M12 17v.5" /></svg>
        <span>Could not load original note</span>
        <button type="button" onClick={retry}>Retry</button>
      </div>
    )
  }
  return (
    <div class="parent-preview loading" aria-label="Loading original note" aria-busy="true">
      <div class="parent-rail"><span class="sk-avatar" /><span class="parent-line" aria-hidden="true" /></div>
      <div class="parent-main"><span class="sk-bar" style="width: 110px; margin-top: 6px" /><span class="sk-bar" /><span class="sk-bar" style="width: 70%" /></div>
    </div>
  )
}

/** The parent once loaded. `trusted(pubkey)` (the Vault lists): a stranger's avatar stays blank and their https photo
 *  is left out. Not given (the feeds), they load. */
export function ParentCard({ ev, trusted }) {
  const ok = trusted ? !!trusted(ev.pubkey) : true
  const media = mediaUrls(ev).filter(u => mediaType(u) !== "video")
  const shown = !!media[0] && ok
  const text = plainText(ev.content)
  // Owns its clicks, so the reply card around it never opens the reply instead. A ⌘/Ctrl-click or a middle-click
  // opens the parent in a new tab, as the card does for its own note.
  const open = e => {
    if (e.target.closest("a, button")) return
    if (e.type === "auxclick" && e.button !== 1) return
    e.stopPropagation()
    if (e.metaKey || e.ctrlKey || e.button === 1) { window.open(`#/thread/${ev.id}`, "_blank", "noopener"); return }
    location.hash = `#/thread/${ev.id}`
  }
  return (
    <div class="parent-preview" role="link" tabIndex={0} aria-label="Open the note this replies to" onClick={open} onAuxClick={open} onKeyDown={e => e.key === "Enter" && open(e)}>
      <div class="parent-rail"><AvatarMenu pubkey={ev.pubkey} load={ok} /><span class="parent-line" aria-hidden="true" /></div>
      <div class="parent-main">
        <div class="parent-head">
          <a class="parent-name" href={`#/profile/${ev.pubkey}`} onClick={e => e.stopPropagation()}><AuthorName pubkey={ev.pubkey} /></a>
          <Badges pubkey={ev.pubkey} note={ev} />
          <time datetime={new Date(ev.created_at * 1000).toISOString()}>{ago(ev.created_at)}</time>
        </div>
        {text && <p class="parent-text">{text}</p>}
        {shown && <HeldMedia key={media[0]} url={media[0]} said={imageItem(media[0], ev.tags)} cls="parent">
          <MediaImage item={imageItem(media[0], ev.tags)} author={ev.pubkey} loading="lazy" onError={e => e.currentTarget.classList.add("failed")} />
        </HeldMedia>}
      </div>
    </div>
  )
}
