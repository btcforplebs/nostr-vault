// A whole conversation in the feed, as on the iPhone (FeedThreadCard): the root, then its replies as indented lines
// under a rail. A click on a line opens it in place into the full note with its action bar; a click on the open note
// goes to the thread, as the iPhone's first and second taps do. One note is open across the whole feed (`openId`).
// Past COLLAPSED_REPLIES the fold shows only the newest replies, since a new reply is what lifted the thread; it opens
// in place. "Open thread" under a conversation goes straight to it. A root still being fetched says so above the
// replies; a root no relay has gets no line at all, so the replies read as posts. `rootHidden` (blocks.js hiddenWhy):
// a blocked person's root gets no line either, as on the iPhone; a muted one is a "Post hidden" line with Show.
// Muted words are one row for the thread, "Thread contains muted words" with Show (net/muted-thread.js).
import { memoCard } from "./memo-card.js"
import { useState } from "preact/hooks"
import { CondensedNote } from "./CondensedNote.jsx"
import { NoteCard } from "./NoteCard.jsx"
import { COLLAPSED_REPLIES, latestReplies, repliesOf } from "../net/feed-layout.js"
import { repostInner, threadRefs } from "../net/thread.js"
import { lineLimit } from "../net/line-limits.js"
import { HiddenPost, MutedThreadRow, useHidden } from "./HiddenPost.jsx"
import { WordHidden } from "./WordHidden.jsx"
import { useBlocked } from "./QuotedNote.jsx"
import { hiddenWhy } from "../net/blocks.js"
import { foldedLines, withRow, wordHidden } from "../net/muted-thread.js"

// `lines`: the root's lines (Settings › Feed Text, Threaded View, 5 by default); a reply shows one fewer.
// `fullBy`: a pubkey whose lines are always drawn open, the full note with its action bar (By person: every note of
// the person open there gets Reply, Repost, Quote, Like and Zap without a first tap; others' lines stay condensed).
export function FeedThreadCard({ thread: whole, lines = lineLimit("threaded"), openId, setOpenId, rootUnavailable = false, rootHidden = null, memoryOnly = false, fullBy = null }) {
  const [unfolded, setUnfolded] = useState(false)
  // A blocked person's root takes its direct replies with it, as the feed's own filter does once it knows who wrote
  // the parent (blocks.js visibleNotes); a root fetched for the card is known only here.
  const blocked = useBlocked()
  const [open, setOpen] = useState(false) // Show on the muted-words row: until the card goes
  const entries = whole.entries.filter(e => hiddenWhy(e.note, blocked) !== "blocked" && !(rootHidden === "blocked" && threadRefs(e.note).parent === whole.rootId))
  const thread = entries.length < whole.entries.length ? { ...whole, entries } : whole
  const [rootStill, show] = useHidden(rootHidden)
  const all = repliesOf(thread)
  // The first post has a muted word: with replies here the whole thread is the row; alone it keeps its own (WordHidden).
  if (all.length && !open && (rootHidden === "word" || (!rootHidden && thread.root && wordHidden(thread.root, blocked))))
    return <article class="note thread-card" data-thread-root={thread.rootId}><MutedThreadRow onShow={() => setOpen(true)} /></article>
  const rootWhy = open && rootStill === "word" ? null : rootStill
  const root = rootWhy ? null : thread.root
  // Replies with one, and every answer under them, are the row. Show opens them all, so none is left in the fold.
  const folded = open ? new Set() : foldedLines(all, blocked)
  const readable = folded.size ? all.filter(e => !folded.has(e.note.id)) : all
  const shown = unfolded ? readable : latestReplies({ ...thread, entries: readable }, COLLAPSED_REPLIES)
  const hidden = readable.length - shown.length
  const rows = withRow(all.filter(e => folded.has(e.note.id) || shown.includes(e)), folded, e => e.note.id)
  const anchor = (rootHidden === "blocked" ? null : thread.root) ?? (readable[0] ?? all[0])?.note
  if (rootHidden === "blocked" && !all.length) return null
  const draw = (note, depth) => (openId && openId === shownId(note)) || (fullBy && note.pubkey === fullBy)
    ? <OpenNote key={note.id} note={note} depth={depth} memoryOnly={memoryOnly} tapped={!fullBy || note.pubkey !== fullBy} />
    : <CondensedNote key={note.id} event={note} depth={depth} lines={depth ? Math.max(1, lines - 1) : lines}
        onOpen={setOpenId && (n => setOpenId(n.id))} />
  const line = (note, depth) => all.length ? draw(note, depth) : <WordHidden key={note.id} event={note}>{draw(note, depth)}</WordHidden>
  return (
    <article class="note thread-card" data-thread-root={thread.rootId}>
      {root ? line(root, 0)
        : rootWhy ? rootWhy !== "blocked" && <HiddenPost why={rootWhy} onShow={show} />
        : !rootUnavailable && <div class="thread-missing muted"><BubblesIcon />Loading the start of this thread…</div>}
      {hidden > 0 && <FoldButton icon="M7 4v8a4 4 0 0 0 4 4h8M15 12l4 4-4 4" onClick={() => setUnfolded(true)}>
        Show {hidden} earlier {hidden === 1 ? "reply" : "replies"}</FoldButton>}
      {rows.map(e => e.fold ? <MutedThreadRow key="muted" onShow={() => { setOpen(true); setUnfolded(true) }} /> : line(e.note, e.depth))}
      {unfolded && readable.length > COLLAPSED_REPLIES && <FoldButton icon="M6 15l6-6 6 6" onClick={() => setUnfolded(false)}>Show fewer replies</FoldButton>}
      {all.length > 0 && anchor && <a class="thread-open-link" href={`#/thread/${anchor.id}`}>Open thread<Chevron /></a>}
    </article>
  )
}

/** The id a line opens under: a repost opens the note it carries if that note's signature checks, as its line shows;
 *  otherwise the repost itself, so a forged inner id can't aim Open thread at another note. */
export function shownId(note) {
  return (note.kind === 6 && repostInner(note)?.id) || note.id
}

/** A line opened in place: the full note and its actions, on the line's rail and indent so nothing shifts sideways.
 *  The card's own click goes to the thread: the second tap. `tapped`: a tap opened it. A note always drawn open (By
 *  person) isn't: the list makes no room for it (tap-line.js fitTapRoom). */
function OpenNote({ note, depth, memoryOnly, tapped }) {
  return (
    <div class={`thread-open${depth ? " reply" : ""}`} data-tap-open={tapped ? shownId(note) : undefined} style={depth ? `--indent: ${Math.min(depth, 4) * 14}px` : undefined}>
      {depth > 0 && <span class="condensed-rail" aria-hidden="true" />}
      <NoteCard event={note} memoryOnly={memoryOnly} />
    </div>
  )
}

function FoldButton({ icon, onClick, children }) {
  return (
    <button type="button" class="thread-fold" onClick={onClick}>
      <svg viewBox="0 0 24 24" width="11" height="11" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={icon} /></svg>
      {children}
    </button>
  )
}

const Chevron = () => (
  <svg viewBox="0 0 24 24" width="11" height="11" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 5l7 7-7 7" /></svg>
)
const BubblesIcon = () => (
  <svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linejoin="round" aria-hidden="true"><path d="M3 5h12v8H8l-4 3v-3H3zM18 9h3v8h-1v3l-4-3h-5v-2" /></svg>
)


/** A thread's shape for FeedThreadCardMemo: its root and every line, by id and depth. buildThreads makes new thread
 *  objects whenever the feed's list changes; a card whose thread is the same shape needn't draw again. */
const threadShape = t => `${t?.rootId}|${t?.root?.id ?? ""}|${(t?.entries ?? []).map(e => `${e.note.id}:${e.depth}`).join(",")}`
export const sameThread = (a, b) => a === b || threadShape(a) === threadShape(b)

/** FeedThreadCard for the Feed's list (FeedRows): drawn again only when its thread's shape, the note open in it
 *  (`openId`, null unless it is this card's), or another prop changed. `setOpenId` isn't compared: an older copy
 *  opens the same way (feed-tap.js keeps the open id outside the render). Feed perf review 11-27, #2 and #7. */
export const FeedThreadCardMemo = memoCard(FeedThreadCard, { thread: sameThread, setOpenId: false })

/** `openId` when the open note is one of this thread's lines, else null, so only that card draws when it changes. */
export const openIn = (thread, openId) =>
  openId && ((thread.root && shownId(thread.root) === openId) || thread.entries.some(e => shownId(e.note) === openId)) ? openId : null
