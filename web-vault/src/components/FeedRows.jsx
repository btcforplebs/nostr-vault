// The Feed's notes in the layout picked for it (net/feed-layout.js): full cards or thread cards.
// In a thread card a click opens a line in place into the full note, one at a time across the feed, and a
// click on the open note goes to its thread (the iPhone's expandedNoteId). For threads, a root the feed doesn't carry
// is fetched (Haven, then the read relays) into memory only; the card says "Loading the start of this thread…" until
// it lands, and drops the line if no relay has it. A reply's parent the card lacks is fetched the same way, so the
// reply sits under it, as in note detail; a parent a block or mute hides stays out. A root someone blocked wrote gets no line; a muted one is a
// "Post hidden" line with Show (FeedThreadCard rootHidden). A note the feed itself carries that only a muted word hides
// is a "Hidden: muted word" row with Show (WordHidden.jsx).
import { Fragment } from "preact"
import { useEffect, useMemo, useState } from "preact/hooks"
import { Ranked } from "./PopularRankLine.jsx"
import { useFeedTap } from "./feed-tap.js"
import { NoteCardMemo } from "./NoteCard.jsx"
import { FeedThreadCardMemo, openIn } from "./FeedThreadCard.jsx"
import { hasKindBody } from "./FeedKinds.jsx"
import { buildThreads, missingParents } from "../net/feed-layout.js"
import { fetchNotes } from "../net/notifications.js"
import { fetchFromParentRelays } from "../net/parent-hints.js"
import { fetchProfiles } from "../net/profiles.js"
import { threadRefs } from "../net/thread.js"
import { isNoteComment } from "../net/feed-kinds.js"
import { hiddenWhy } from "../net/blocks.js"
import { useBlocked } from "./QuotedNote.jsx"
import { WordHidden } from "./WordHidden.jsx"
import { hiddenOnlyByWord } from "../net/word-hidden.js"

/** `rankOf(id)` -> { rank, score } or null: Popular's rank line above a card (PopularRankLine.jsx). `fullBy`: a pubkey
 *  whose notes a thread card draws as full notes with the action bar, not lines to tap open (By person). */
export function FeedRows({ notes, layout, keepFeedOrder = false, memoryOnly = false, fetchRoots, rankOf = null, fullBy = null }) {
  // The open post glides to the tap line (feed-tap.js); while one is open, room under the list lets the last ones reach it.
  const [openId, setOpenId] = useFeedTap()
  const room = openId && <div class="tap-room" aria-hidden="true" />
  if (layout === "threaded") return <><Threads notes={notes} keepFeedOrder={keepFeedOrder} fetchRoots={fetchRoots} memoryOnly={memoryOnly} openId={openId} setOpenId={setOpenId} rankOf={rankOf} fullBy={fullBy} />{room}</>
  // A reply shows the note it answers above it, unless that note is the very next row (the iPhone's parentIsNext).
  return notes.map((n, i) => <Fragment key={n.id}><Ranked id={n.id} rankOf={rankOf}><WordHidden event={n} class="note"><NoteCardMemo event={n} memoryOnly={memoryOnly} showParent={!!threadRefs(n).parent && notes[i + 1]?.id !== threadRefs(n).parent} /></WordHidden></Ranked></Fragment>)
}

function Threads({ notes, keepFeedOrder, fetchRoots, memoryOnly, openId, setOpenId, rankOf, fullBy }) {
  // id -> the root event, or null once a fetch came back without it.
  const [fetched, setFetched] = useState(() => new Map())
  // A root is pulled in for its replies, so the feed's filter never saw it: it gets the mute and block check here.
  const blocked = useBlocked()
  const threads = useMemo(() => buildThreads(notes.filter(n => n.kind === 1 || n.kind === 6 || isNoteComment(n) || hasKindBody(n)), { keepFeedOrder, resolve: id => fetched.get(id) ?? null }), [notes, fetched, keepFeedOrder])
  const rootIds = threads.filter(t => !t.root && !fetched.has(t.rootId)).map(t => t.rootId)
  const parentIds = threads.flatMap(missingParents).filter(id => !fetched.has(id) && !rootIds.includes(id))
  const missing = [...rootIds, ...new Set(parentIds)]
  const key = missing.join()
  useEffect(() => {
    if (!missing.length || !fetchRoots) return
    let live = true
    fetchRoots(missing, notes).then(found => {
      if (!live) return
      setFetched(prev => {
        const next = new Map(prev)
        for (const id of rootIds) { const ev = found?.get(id); next.set(id, ev?.kind === 1 ? ev : null) }
        // A parent may be a note comment; one a block or mute hides (not only a muted word) is left out.
        for (const id of parentIds) {
          const ev = found?.get(id)
          next.set(id, (ev?.kind === 1 || isNoteComment(ev)) && (!hiddenWhy(ev, blocked) || hiddenOnlyByWord(ev, blocked)) ? ev : null)
        }
        return next
      })
    }).catch(() => {})
    return () => { live = false }
  }, [key])
  // Memo cards (FeedThreadCardMemo): a live note or a wider draw window redraws only the cards it changed, and opening
  // a line redraws the card it is in and the one it left, not every card (Feed perf review 11-27, #2 and #7).
  return threads.map(t => <Fragment key={t.rootId}><Ranked id={t.rootId} rankOf={rankOf}><FeedThreadCardMemo thread={t} openId={openIn(t, openId)} setOpenId={setOpenId} memoryOnly={memoryOnly} fullBy={fullBy}
    rootUnavailable={!t.root && fetched.has(t.rootId)} rootHidden={t.root && !hiddenOnlyByWord(t.root, blocked) ? hiddenWhy(t.root, blocked) : null} /></Ranked></Fragment>)
}

// Roots asked for this page load, id -> { ev (null when nobody had it), at }: coming back to the Feed draws them from
// here rather than asking the relays for the same roots again. One nobody had is asked again after ROOT_RETRY_MS.
const roots = new Map()
export const ROOT_RETRY_MS = 5 * 60_000
export const forgetRoots = () => roots.clear() // tests

/**
 * Fetch thread roots for the Feed: this page load's, then Haven /feed (often a follow's note) and outbox, then the
 * read relays; the roots are written nowhere. Their authors are often not followed, so their names are fetched too:
 * `save: false` keeps those in memory (Global, Popular).
 */
export const rootFetcher = (vault, relays, { save = true, names = fetchProfiles, now = Date.now, parentRelays = fetchFromParentRelays } = {}) => async (ids, notes = []) => {
  const t = now()
  const found = new Map(), ask = []
  for (const id of new Set(ids)) {
    const r = roots.get(id)
    if (r?.ev) found.set(id, r.ev)
    else if (!r || t - r.at >= ROOT_RETRY_MS) ask.push(id)
  }
  if (!ask.length) return found
  const local = new Map()
  try { for (const ev of await vault.feed.query({ ids: ask })) local.set(ev.id, ev) } catch {}
  const rest = ask.filter(id => !local.has(id))
  const got = new Map([...local, ...(rest.length ? await fetchNotes(vault, rest, relays) : [])])
  // Still missing: the replies' e-tag hints and the roots' authors' relays (Android's rule).
  const gone = rest.filter(id => !got.has(id))
  if (gone.length && notes.length) for (const [id, ev] of await parentRelays({ vault, events: notes, ids: gone, relays }).catch(() => new Map())) got.set(id, ev)
  for (const id of ask) {
    const ev = got.get(id) ?? null
    roots.set(id, { ev, at: t })
    if (ev) found.set(id, ev)
  }
  const authors = [...got.values()].map(ev => ev.pubkey)
  if (authors.length) names(vault, authors, relays, { save }).catch(() => {})
  return found
}
