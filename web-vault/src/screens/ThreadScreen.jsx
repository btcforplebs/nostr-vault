// A note's thread: the root, then its replies indented under what they answer. Rendered only from Haven /feed;
// the network fills /feed in the background. Read-only: nothing here signs.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { NoteCard } from "../components/NoteCard.jsx"
import { buildThread, dialAgain, flattenThread, readThread, repostedNote, rootIdOf, syncThread } from "../net/thread.js"
import { cardCopy } from "../net/feed-roots.js"
import { DEFAULT_RELAYS, pool, uniq } from "../net/pool.js"
import { fetchProfiles } from "../net/profiles.js"
import { isBlockedNote, visibleReplies } from "../net/blocks.js"
import { blockedWithoutWords } from "../net/word-hidden.js"
import { foldedReplies, withRow, wordHidden } from "../net/muted-thread.js"
import { MutedThreadRow } from "../components/HiddenPost.jsx"
import { useBlocks } from "../components/useBlocks.js"
import { useWebTrust } from "../components/useWebTrust.js"
import { splitOutside } from "../net/web-trust.js"
import { useShowsOutside } from "../components/OutsideFold.jsx"
import { ArticleReader } from "../readers/ArticlesScreen.jsx"
import { SkeletonRows } from "../components/FeedExtras.jsx"
import { compose, myReaction, onActionState } from "../net/actions.js"
import { quotedById } from "../net/quotes.js"
import { SNO_KIND } from "../readers/sno.js"
import { landOn, tapLine } from "../components/tap-line.js"
import { onReaderScroll } from "../components/motion.js"
import { useReplyTap } from "../components/thread-tap.js"
import { ThreadRootMissing, useRootRetry } from "../components/ThreadRootMissing.jsx"
import { engagementTarget } from "../net/engagement-target.js"

if (import.meta.env) import("../styles/thread.css")

const MAX_INDENT = 4 // deeper replies line up with depth 4, so a long chain still fits a phone
const LOADING = "Loading replies…"
const REDRAW_MS = 150 // at most one redraw per this while replies stream in
const PROFILE_BATCH_MS = 250
const REACTION_BATCH_MS = 400 // notes streaming in are asked for their reactions together, not one request each
const REACTION_IDS = 100 // note ids per reactions request
const CHUNK = 30 // replies drawn per frame on a long thread, so the first ones show without waiting for the rest

/** Where the thread for `id` opens, from Haven /feed alone (so offline too). A stored note opens under its root.
 *  A reposted note is not stored, only the kind 6 carrying it: it opens under its real root when /feed has that
 *  root, otherwise under itself. `extra` is that carried note, which /feed's reply query can't return.
 *  -> { rootId, extra: [event] } */
export async function threadStart(vault, id) {
  const [stored] = await vault.feed.query({ ids: [id] })
  if (stored) return { rootId: selfRooted(stored) ? stored.id : rootIdOf(stored), extra: [] }
  // A 3D object opened from its quote card: Haven /feed doesn't keep kind 33331, the quote cache has it.
  const quoted = quotedById(id)
  if (quoted?.kind === SNO_KIND) return { rootId: id, extra: [quoted] }
  const carried = await repostedNote(vault, id)
  if (!carried) return { rootId: id, extra: [] }
  const rid = rootIdOf(carried)
  const rootStored = rid !== id && (await vault.feed.query({ ids: [rid] })).length > 0
  return { rootId: rootStored ? rid : id, extra: [carried] }
}

/** Posts other than notes and reposts (an article, a poll, a highlight) start their own thread. */
const selfRooted = ev => !!ev && ev.kind !== 1 && ev.kind !== 6

/** `by`: who reposted the opened note, when it was opened from a repost
 *  (#/thread/<id>?by=<pubkey>): the opened note keeps their tappable "reposted" line. */
export function ThreadScreen({ ctx, id, by = null }) {
  const { vault, account } = ctx
  const relays = uniq([...account.relays.read, ...DEFAULT_RELAYS])
  const [rootId, setRootId] = useState(null)
  const [thread, setThread] = useState(null)
  const [status, setStatus] = useState("")
  const extra = useRef([])
  const { blocked } = useBlocks(ctx)
  const web = useWebTrust(ctx)
  const showsOutside = useShowsOutside() // Settings: "Show 'Outside your web' under posts"
  const [showOutside, setShowOutside] = useState(false)
  useEffect(() => setShowOutside(false), [id])

  // Each run is for one id: once the screen has moved on, `isLive()` is false and the run touches nothing, so a late
  // read or sync for the previous thread can't take over this one's root, extra or status. Reads can also overlap
  // while replies stream in: only the latest one started is drawn, so an older, shorter read finishing late can't
  // take replies back off the screen.
  const reads = useRef(0)
  const reload = async (rid, isLive) => {
    if (!isLive()) return
    const n = ++reads.current
    const evs = await readThread(vault, rid)
    if (n !== reads.current) return
    // The first post, and the opened one, as the feed's thread card has them, for when /feed and the relays don't.
    const all = [...evs, ...extra.current, cardCopy(rid), cardCopy(id)].filter(Boolean)
    const t = buildThread(rid, all)
    // buildThread roots only notes; an article, poll or highlight is the root of its own thread.
    if (!t.root) t.root = all.find(e => e.id === rid && selfRooted(e)) ?? null
    // The opened note came after the ask had given up on it, and is a reply: its thread starts at its own first post,
    // which may be missing (and is then asked for). A reposted note opens under itself (threadStart).
    const start = rid === id && t.root?.kind === 1 && !extra.current.some(e => e.id === id) ? rootIdOf(t.root) : rid
    if (start !== rid) {
      if (isLive()) setRootId(start)
      return reload(start, isLive)
    }
    if (isLive()) setThread(t)
  }
  // What the relays send is stored as it lands and drawn at most every REDRAW_MS, so replies stream in.
  const redraw = useRef(null)
  const scheduleReload = (rid, isLive) => {
    if (redraw.current) return
    redraw.current = setTimeout(() => { redraw.current = null; if (isLive()) reload(rid, isLive).catch(() => {}) }, REDRAW_MS)
  }
  // An article, poll or highlight is its own thread's root, whatever notes it tags.
  const rootFor = (self, note, rootId) => selfRooted(self ?? (note?.id === id ? note : null)) ? id : rootId
  // `quiet`: an ask the thread makes by itself (useRootRetry) leaves what is on screen up until something arrives.
  const sync = async (isLive, { quiet = false } = {}) => {
    if (!navigator.onLine) return setStatus("Offline: showing the saved thread")
    if (!quiet) setStatus(LOADING)
    const settle = words => setStatus(was => quiet && was === LOADING ? was : words) // Try again, tapped meanwhile, has its own end
    let rid = null
    try {
      const synced = await syncThread(vault, id, relays, {
        onRoot: async (rootId, note) => {
          if (!isLive()) return
          const [self] = await vault.feed.query({ ids: [id] })
          rid = rootFor(self, note, rootId)
          if (isLive()) { setRootId(rid); scheduleReload(rid, isLive) }
        },
        onProgress: () => { if (rid && isLive()) scheduleReload(rid, isLive) },
      })
      if (!isLive()) return
      const [self] = await vault.feed.query({ ids: [id] })
      // A 3D object isn't kept in /feed: the one the relays returned is carried in memory, as a repost's note is.
      if (!self && synced.note?.id === id && synced.note.kind === SNO_KIND && !extra.current.some(e => e.id === id)) extra.current = [...extra.current, synced.note]
      rid = rootFor(self, synced.note, synced.rootId)
      setRootId(rid)
      await reload(rid, isLive)
      if (isLive()) settle("")
      // A slower relay's late replies: draw them once they are in.
      synced.done.then(() => isLive() && reload(rid, isLive)).catch(() => {})
    } catch (e) { if (isLive()) settle(`Couldn't load replies (${e?.message ?? e}): showing the saved thread`) }
  }

  const current = useRef(() => false) // the opened note's isLive, for asking again
  const askAgain = opts => { dialAgain(relays); return sync(current.current, opts) }

  useEffect(() => {
    let live = true
    const isLive = () => live
    current.current = isLive
    ;(async () => {
      const start = await threadStart(vault, id)
      if (!live) return // a late run for the previous id: its carried note isn't this thread's
      const rid = start.rootId
      extra.current = start.extra
      setRootId(rid)
      await reload(rid, isLive)
      if (live) await sync(isLive)
    })().catch(e => { if (live) setStatus(String(e?.message ?? e)) })
    return () => { live = false; clearTimeout(redraw.current); redraw.current = null }
  }, [id])

  // Names and pictures: the authors not yet asked, in one batch at most every PROFILE_BATCH_MS, so replies streaming in
  // make a few profile requests, not one per redraw, and the first names don't wait for the stream to end.
  const asked = useRef(new Set()), authorsNow = useRef([]), profileTimer = useRef(null)
  useEffect(() => { asked.current = new Set() }, [id])
  useEffect(() => () => clearTimeout(profileTimer.current), [])
  useEffect(() => {
    if (!thread) return
    const authors = uniq([thread.root?.pubkey, ...flattenThread(thread.replies).map(r => r.event.pubkey)].filter(Boolean))
    authorsNow.current = authors
    const ask = () => {
      const fresh = authorsNow.current.filter(pk => !asked.current.has(pk))
      if (!fresh.length) return
      fresh.forEach(pk => asked.current.add(pk))
      // A failed ask is forgotten, so the next change asks again.
      fetchProfiles(ctx.vault, fresh, relays).catch(() => fresh.forEach(pk => asked.current.delete(pk)))
      profileTimer.current = setTimeout(() => { profileTimer.current = null; ask() }, PROFILE_BATCH_MS)
    }
    if (!profileTimer.current) ask()
  }, [thread])

  // Blocked people's replies are left out when drawn, not when stored, so unblocking brings them back. Replies from
  // outside your web of trust fold under "Outside your web" (net/web-trust.js); the thread's author and the reply
  // that was opened always show.
  // Posts with a muted word are one row with Show, for the whole thread when its first post has one (net/muted-thread.js).
  // Blocked people are out before that, so Show can't bring one back.
  const people = blockedWithoutWords(blocked)
  const [openedRoot, setOpenedRoot] = useState(null) // the thread whose row was opened, until it is left
  useEffect(() => setOpenedRoot(r => (r === rootId ? r : null)), [rootId])
  const opened = openedRoot !== null && openedRoot === rootId, openRow = () => setOpenedRoot(rootId)
  const whole = !opened && !!thread?.root && wordHidden(thread.root, blocked)
  const replies = thread && !whole ? visibleReplies(thread.replies, people) : []
  const folded = opened ? new Set() : foldedReplies(replies, blocked)
  const split = thread ? splitOutside(replies, pk => web.inside(pk, [thread.root?.pubkey].filter(Boolean)), ev => ev.id === id)
    : { replies: [], outside: [] }
  const lines = withRow(flattenThread(split.replies), folded, r => r.event.id) // what is drawn: posts, and the row
  const outside = withRow(split.outside, folded, e => e.id, lines.some(l => l.fold)), outsidePosts = outside.filter(e => !e.fold)
  const rows = lines.filter(l => !l.fold)
  const shown = useChunks(lines.length, lines.findIndex(r => r.event?.id === id), rootId ?? id)
  const rootBlocked = thread?.root && isBlockedNote(thread.root, people)
  // A tapped reply goes to the centre (thread-tap.js).
  const tap = useReplyTap(id, [whole ? null : thread?.root?.id, ...rows.map(r => r.event.id), ...outsidePosts.map(e => e.id)].filter(Boolean))
  // Every note in the thread carries its own reactions and reposts, inside its card (a hook: before the early return).
  const reactionsOf = useThreadReactions(ctx, [thread?.root && !rootBlocked && !whole ? thread.root.id : null, ...lines.slice(0, shown).filter(l => !l.fold).map(r => r.event.id),
    ...(showOutside ? outsidePosts.map(e => e.id) : [])].filter(Boolean), relays)
  // While the relays are asked, a missing root or an empty reply list may still arrive: placeholders, not "none".
  const syncing = status === LOADING
  const rootMissing = !!thread && !thread.root && !!rootId && !syncing
  useRootRetry({ missing: rootMissing, id, ask: () => askAgain({ quiet: true }) })
  // An article opens as the article, with its likes, comments, zaps and highlights, as the iPhone's does.
  if (thread?.root?.kind === 30023 && !rootBlocked && !whole) return <main class="screen"><ArticleReader event={thread.root} ctx={ctx} onBack={() => history.back()} /></main>
  // The note that was opened: the root, or the reply tapped further down (the iPhone's focused note).
  const focused = thread && (rows.find(r => r.event.id === id)?.event ?? (thread.root && !rootBlocked && !whole ? thread.root : null))
  const readOnly = !!ctx.signer?.readOnly
  const stats = note => <ReactionSummary ctx={ctx} note={note} events={reactionsOf(note.id)} />
  return (
    <main class="screen thread-screen" ref={tap.screen} onClick={tap.onClick}>
      {/* The iPhone's thread sheet: Done on the left, an action capsule on the right (NoteDetailView toolbar). */}
      <header class="thread-bar">
        <button type="button" class="thread-done" onClick={() => history.back()}>Done</button>
        <div class="thread-capsule">
          <button type="button" class="thread-capsule-btn" aria-label="Reply" title={readOnly ? "Read-only: sign in with a key to reply" : "Reply"}
            disabled={!focused || readOnly} onClick={() => focused && compose("reply", focused)}>
            <svg viewBox="0 0 24 24" width="22" height="22" fill="currentColor" aria-hidden="true"><path d="M10 9V5l-7 7 7 7v-4.1c5 0 8.5 1.6 11 5.1-1-5-4-10-11-11z" /></svg>
          </button>
        </div>
      </header>
      {status && <div class="status-line">{status}</div>}
      {thread === null ? <SkeletonRows count={3} label="Opening the thread…" />
        : whole ? <MutedThreadRow onShow={openRow} />
        : <>
            {rootBlocked ? <p class="empty">This note is from someone you blocked.</p>
              : thread.root ? <Focus on={thread.root.id === focused?.id} anchor tapped={tap.tapped}><NoteCard event={thread.root} footer={stats(thread.root)} reposter={thread.root.id === id ? by : null} /></Focus>
              : syncing ? <SkeletonRows count={1} label="Finding the note this thread starts from…" />
              : rootMissing && <ThreadRootMissing onRetry={() => askAgain()} />}
            {(lines.length > 0 || thread.root) && <h3 class="thread-replies-label">Replies</h3>}
            {lines.slice(0, shown).map(({ event, depth, fold, first }) => fold
              ? <div key="muted" style={{ paddingLeft: `${Math.min(first.depth - 1, MAX_INDENT) * 16}px` }}><MutedThreadRow onShow={openRow} /></div>
              : (
              <div key={event.id} style={{ paddingLeft: `${Math.min(depth - 1, MAX_INDENT) * 16}px` }}>
                <Focus on={event.id === focused?.id}><NoteCard event={event} footer={stats(event)} reposter={event.id === id ? by : null} /></Focus>
              </div>
            ))}
            {outside.length > 0 && showsOutside && <button type="button" class="thread-outside-toggle" aria-expanded={showOutside}
              onClick={() => setShowOutside(v => !v)}>
              {showOutside ? "Hide" : "Show"} {outside.length} {outside.length === 1 ? "reply" : "replies"} from outside your web
            </button>}
            {showOutside && showsOutside && outside.map(event => event.fold ? <MutedThreadRow key="muted" onShow={openRow} /> : <div key={event.id} class="thread-outside"><NoteCard event={event} footer={stats(event)} /></div>)}
            {!lines.length && (!outside.length || !showsOutside) && thread.root && (syncing ? <SkeletonRows count={2} label={LOADING} /> : <p class="empty">No replies yet.</p>)}
          </>}
    </main>
  )
}

/** How many of `total` rows to draw: CHUNK more each frame until all are in, and at least up to the focused row, so a
 *  reply opened deep in a long thread is drawn at once and can scroll into view. Starts over for a new thread. */
function useChunks(total, focusAt, key) {
  const [n, setN] = useState(CHUNK)
  useEffect(() => setN(CHUNK), [key])
  const want = Math.max(n, focusAt + 1)
  useEffect(() => {
    if (want >= total) return
    const next = () => setN(Math.max(want, n) + CHUNK)
    const raf = globalThis.requestAnimationFrame
    const h = raf ? raf(next) : setTimeout(next, 16)
    return () => (raf ? globalThis.cancelAnimationFrame(h) : clearTimeout(h))
  }, [want, total])
  return Math.min(want, total)
}

// The focused note (the iPhone's orange border and glow, styled as `.note-card.focused` with the note rows), marked for
// screen readers. Every note has the box, focused or not, so a tap that moves the focus doesn't draw the note again. The
// thread always opens at its first post (`anchor`, the root only): a reply tapped in a thread card is highlighted where
// it sits, not scrolled to (Logen's fix A, 2026-11-08); one tapped on this screen goes to the centre (thread-tap.js). On
// a phone the root's top goes on the tap line, 20 px under the bar's buttons, and is put back there each time the thread
// grows (images sizing), until the reader scrolls. The desktop pane scrolls on its own, so there it is only scrolled into
// view.
function Focus({ on, anchor = false, tapped, children }) {
  const el = useRef(null)
  useLayoutEffect(() => {
    const card = el.current
    if (!anchor || !card?.closest) return
    if (card.closest(".desk-app")) { card.scrollIntoView?.({ block: "center" }); return }
    const screen = card.closest(".thread-screen")
    let held = true
    const land = () => held && !tapped?.current && landOn(card, tapLine(screen?.querySelector(".thread-bar")))
    land()
    const grows = globalThis.ResizeObserver && screen ? new ResizeObserver(land) : null
    grows?.observe(screen)
    const stop = onReaderScroll(() => { held = false; grows?.disconnect() })
    return () => { stop(); grows?.disconnect() }
  }, [anchor])
  return on ? <div class="note-card focused" aria-current="true" ref={el}>{children}</div> : <div ref={el}>{children}</div>
}

/** The focused note's reactions as chips, as under the iPhone's focused note: each emoji with how many people sent it,
 *  then reposts. One per person per emoji; "-" is a dislike (NIP-25) and not shown. `mine` ({ pubkey, emoji }) is this
 *  account's reaction as made here, counted at once and in place of what the relays had for it (emoji null: taken
 *  back). Pure, for the tests. -> { reactions: [{ emoji, count }] most first, reposts } */
export function reactionSummary(events, noteId, mine = null) {
  const byEmoji = new Map(), reposters = new Set(), seen = new Set()
  for (const ev of events) {
    if (!ev?.id || seen.has(ev.id) || !Array.isArray(ev.tags)) continue
    seen.add(ev.id)
    if (engagementTarget(ev) !== noteId) continue // a relay answers any `e` tag; count it on its target only
    if (ev.kind === 6) { reposters.add(ev.pubkey); continue }
    if (ev.kind !== 7) continue
    const c = typeof ev.content === "string" ? ev.content.trim() : ""
    if (c === "-") continue
    const emoji = c === "" || c === "+" ? "❤️" : c // "+" and empty are a like, as the iPhone shows them
    if (!byEmoji.has(emoji)) byEmoji.set(emoji, new Set())
    byEmoji.get(emoji).add(ev.pubkey)
  }
  if (mine?.pubkey) {
    for (const who of byEmoji.values()) who.delete(mine.pubkey)
    const e = mine.emoji === "" || mine.emoji === "+" ? "❤️" : mine.emoji
    if (e) { if (!byEmoji.has(e)) byEmoji.set(e, new Set()); byEmoji.get(e).add(mine.pubkey) }
  }
  for (const [e, who] of byEmoji) if (!who.size) byEmoji.delete(e)
  const reactions = [...byEmoji].map(([emoji, who]) => ({ emoji, count: who.size }))
    .sort((a, b) => b.count - a.count || a.emoji.localeCompare(b.emoji))
  return { reactions, reposts: reposters.size }
}

/** The thread's reactions and reposts: the ids not yet asked go to the read relays together, at most every
 *  REACTION_BATCH_MS, so a long thread is a few requests and not one per note. Starts over for a new thread.
 *  -> reactionsOf(noteId): its events, or null while not answered yet */
function useThreadReactions(ctx, ids, relays) {
  const [byNote, setByNote] = useState(() => new Map())
  const asked = useRef(new Set()), timer = useRef(null), want = useRef(ids), live = useRef(0)
  const { blocked } = useBlocks(ctx)
  want.current = ids
  useEffect(() => () => { clearTimeout(timer.current); live.current++ }, [])
  const key = ids.join()
  useEffect(() => {
    if (timer.current || !ids.some(id => !asked.current.has(id))) return
    const run = live.current
    timer.current = setTimeout(() => {
      timer.current = null
      if (run !== live.current) return
      const fresh = want.current.filter(id => !asked.current.has(id))
      fresh.forEach(id => asked.current.add(id))
      for (let i = 0; i < fresh.length; i += REACTION_IDS) {
        const batch = fresh.slice(i, i + REACTION_IDS)
        pool.querySync(relays, { kinds: [7, 6], "#e": batch, limit: Math.min(5000, 500 * batch.length) }, { maxWait: 6000 })
          .then(got => {
            if (run !== live.current) return
            setByNote(prev => {
              const next = new Map(prev)
              for (const id of batch) if (!next.has(id)) next.set(id, [])
              for (const ev of got) {
                if (blocked?.has?.(ev.pubkey)) continue
                const target = engagementTarget(ev)
                if (batch.includes(target)) next.get(target).push(ev)
              }
              return next
            })
          })
          // A failed ask is forgotten, so the next change asks again.
          .catch(() => batch.forEach(id => asked.current.delete(id)))
      }
    }, REACTION_BATCH_MS)
  }, [key])
  return id => byNote.get(id) ?? null
}

/** A note's reactions and reposts as chips, inside its card under the actions. `events` is what the relays had for
 *  it (null: not answered yet); draws nothing until there is something to show. */
function ReactionSummary({ ctx, note, events }) {
  const [, redraw] = useState(0)
  useEffect(() => onActionState(id => { if (id === note.id) redraw(n => n + 1) }), [note.id])
  const own = myReaction(note.id)
  const sum = events || own?.emoji ? reactionSummary(events ?? [], note.id, own && { pubkey: ctx?.session?.pubkey, ...own }) : null
  if (!sum || (!sum.reactions.length && !sum.reposts)) return null
  return (
    <div class="reaction-summary" aria-label="Reactions" onClick={e => e.stopPropagation()}>
      {sum.reactions.length > 0 && <span class="reaction-chip">
        {sum.reactions.slice(0, 6).map(r => <span key={r.emoji} class="reaction-item"><span class="reaction-emoji">{r.emoji}</span> {r.count}</span>)}
      </span>}
      {sum.reposts > 0 && <span class="reaction-chip reaction-reposts">
        <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M17 2l4 4-4 4" /><path d="M3 11V9a3 3 0 0 1 3-3h15" /><path d="M7 22l-4-4 4-4" /><path d="M21 13v2a3 3 0 0 1-3 3H3" /></svg>
        {sum.reposts}
      </span>}
    </div>
  )
}
