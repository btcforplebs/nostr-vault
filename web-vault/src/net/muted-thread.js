// A thread with muted words is one row, "Thread contains muted words" with Show (Logen 2026-12-30), not a stack of
// "Hidden: muted word" rows. Its first post has one: the whole thread is that row. Only replies have one: those replies
// and every answer under them are one row, where the first of them would be, and the rest stays readable. Show opens all
// of it until the thread is left. A muted person's posts are taken out before any of this, so Show never brings one back.
// A post with no thread around it keeps its own row (word-hidden.js). Same rows and words in every app.
import { hiddenOnlyByWord, wasShown } from "./word-hidden.js"
import { buildThreads } from "./feed-layout.js"
import { threadRefs } from "./thread.js"

/** True while only a muted word hides `ev`, and its own Show wasn't used. */
export const wordHidden = (ev, blocked) => hiddenOnlyByWord(ev, blocked) && !wasShown(ev.id)

/** The replies the row stands for, in a thread's reply tree ([{ event, children }]). -> Set of ids */
export function foldedReplies(replies, blocked, out = new Set(), under = false) {
  if (!blocked?.words?.length) return out
  for (const n of replies) {
    const fold = under || wordHidden(n.event, blocked)
    if (fold) out.add(n.event.id)
    foldedReplies(n.children, blocked, out, fold)
  }
  return out
}

/** The same for a feed thread's lines, whose order has every parent before its answers (feed-layout.js buildThreads). */
export function foldedLines(entries, blocked) {
  const out = new Set()
  if (!blocked?.words?.length) return out
  for (const { note } of entries) if (wordHidden(note, blocked) || out.has(threadRefs(note).parent)) out.add(note.id)
  return out
}

/** `items` with the folded ones out and one { fold: true, first } where the first was (`had`: that row is already
 *  somewhere else, so none). */
export function withRow(items, folded, idOf, had = false) {
  if (!folded.size) return items
  return items.flatMap(item => {
    if (!folded.has(idOf(item))) return [item]
    if (had) return []
    had = true
    return [{ fold: true, first: item }]
  })
}

/** A feed of full cards: the posts of one thread that the row stands for become one { fold: true, first, rootId }. A
 *  hidden post whose thread has no other post here stays as it is. `opened`: the root ids shown with Show, whose posts
 *  stay in their places and are named in `open`. -> { items, open: Set of ids } */
export function foldFeed(notes, blocked, opened = new Set()) {
  if (!blocked?.words?.length || !notes.some(n => wordHidden(n, blocked))) return { items: notes, open: new Set() }
  const rootOf = new Map(), open = new Set()
  for (const t of buildThreads(notes, { keepFeedOrder: true })) {
    if (t.entries.length < 2) continue
    const all = t.root && wordHidden(t.root, blocked)
    for (const id of all ? t.entries.map(e => e.note.id) : foldedLines(t.entries, blocked)) opened.has(t.rootId) ? open.add(id) : rootOf.set(id, t.rootId)
  }
  const had = new Set()
  const items = notes.flatMap(n => {
    const rootId = rootOf.get(n.id)
    if (!rootId) return [n]
    if (had.has(rootId)) return []
    had.add(rootId)
    return [{ fold: true, first: n, rootId }]
  })
  return { items, open }
}
