// The Feed, with the picker (net/feeds.js). Following and Media are rendered only from Haven /feed; the network fills
// /feed in the background. Global, Hashtag and Popular come from the network into memory only: strangers' notes never
// go into /feed.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { FeedRows, rootFetcher } from "../components/FeedRows.jsx"
import { MediaGrid } from "../components/MediaGrid.jsx"
import { feedPostOpen, savedFeedSpot, useFeedSpot } from "../components/feed-tap.js"
import { tapRoomHeight } from "../components/tap-line.js"
import { TapRoom } from "../components/TapRoom.jsx"
import { settled } from "../components/motion.js"
import { useCardSizes } from "../components/card-sizes.js"
import { AT_TOP_PX, holdBehindPill, holdSpot, readingSpot, rebasePins } from "../components/feed-stay.js"
import { MAX_NOTES, DRAW_NOTES, GROW_PX, KEEP_BELOW, capNotes, capOlder, readLimit, drawNotes, nextDraw, freshNotes, insertNotes, mergeReload, trimmedTop } from "../net/feed-window.js"
import { FeedModeMenu, FeedToolbar } from "../components/FeedPickerMenu.jsx"
import { EditFeeds } from "../components/EditFeeds.jsx"
import { moreFeedsLink } from "../net/feed-stars.js"
import { RelaysBar } from "../components/RelaysBar.jsx"
import { RelaysEmpty } from "../components/RelaysEmpty.jsx"
import { setComposeRelays, withRelays } from "../net/relays-feed.js"
import { FeedDashboard } from "../components/FeedDashboard.jsx"
import { readFeed, syncFeed } from "../net/sync.js"
import { followingRelays, sharedFollowingPlan } from "../net/feed-outbox-plan.js"
import { watchFollowing, watchLive } from "../net/feed-live.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { fetchOlder, olderPoints } from "../net/feed-older.js"
import { countedQuery, feedEnd } from "../net/feed-end.js"
import { fetchProfiles } from "../net/profiles.js"
import { backgroundFill } from "../net/vault-ready.js"
import { markSynced, syncedRecently } from "../net/feed-synced.js"
import { feedReach, gateFeed } from "../net/feed-gate.js"
import { useGateWeb } from "../components/useGateWeb.js"
import { OutsideFold } from "../components/OutsideFold.jsx"
import { useBlocks } from "../components/useBlocks.js"
import { feedList, loadMenu, saveMenu, visibleFeeds, loadChoice, linkChoice, feedRelays, LINK_PARAMS, saveChoice, normalizeTag, fetchStrangerFeed, mergePage, statusGate, heldNotes, holdNotes, noteAuthors, feedKey, readsHaven, globalLike, withScope, saveMediaScope, liveFilters, liveKeeps, trustScoped } from "../net/feeds.js"
import { fetchPopular, audienceKeeps, popularRanks } from "../net/popular.js"
import { fetchCatchUp } from "../net/catchup.js"
import { fetchUnderrated, EMPTY_TEXT as UNDERRATED_EMPTY } from "../net/underrated.js"
import { setEveryone, everyoneLocked } from "../net/global-trust.js"
import { SCREENED_LINE } from "../net/topic-filter.js"
import { EveryoneShieldDialog } from "../components/EveryoneShieldDialog.jsx"
import { EveryoneBanner } from "../components/EveryoneBanner.jsx"
import { discoverNetwork, fetchDiscover } from "../net/discover.js"
import { globalTrust } from "../readers/trust.js"
import { mediaTiles } from "../net/media.js"
import { READERS } from "../readers/index.js"
import { withParam } from "../desktop/routes.js"
import { resolveList } from "../net/list-feed.js"
import { hasLayouts, loadLayout, migrateCondensedLayouts, nextLayout, saveLayout } from "../net/feed-layout.js"
import { applyFilters, layoutFilters, loadFilters, newerNotes, onFilters, saveFilters } from "../net/feed-filters.js"
import { takeFeedReload } from "../net/feed-reload.js"
import { useFeedRetry, FeedFailedEmpty, FirstPublishNote } from "../components/FeedRetry.jsx"
import { markFeedShown } from "../net/feed-shown.js"
import { EmptyFollowing, NewPostsPill, OlderButton, PullIndicator, SkeletonRows, usePullToRefresh, feedScroller, scrollTopOf } from "../components/FeedExtras.jsx"
import { scrollToTop } from "../components/motion.js"

if (import.meta.env) import("../styles/feeds.css")

const PAGE = 100
const OFFLINE = "you're offline"
const LIVE_SINCE_S = 60 // a live REQ opens this far back, so a note whose author's clock is a little behind still arrives
const POPULAR_RECHECK_MS = 10 * 60_000 // Popular is ranked again this often while it is on screen
const OPEN_RETRY_MS = 1500 // new notes wait while a post is open in place; looked at again this often
const EMPTY_RETRY_MS = 60_000 // an empty Discover asks its relays again this often while it is on screen
const MEDIA_PAGE = 300 // most notes have no media, so Media reads more at a time (the iPhone asks for 300)
const FEEDS = feedList(READERS)
const FEED_IDS = FEEDS.map(f => f.id)
const readerFor = mode => READERS.find(r => r.id === mode)
// The saved feed opens again, starred or under More feeds; a link opens its feed: a #tag link its tag, a rail favourite
// its feed, relay or list (net/feeds.js linkChoice).
const pickedChoice = () => withScope(linkChoice(globalThis.location?.hash, FEED_IDS) ?? loadChoice(globalThis.localStorage, FEEDS))
// Once the Feed has taken a link's feed, the address drops it: Back and a reload keep the feed the user is on.
const dropTag = () => history.replaceState(history.state, "", LINK_PARAMS.reduce((h, k) => withParam(h, k, null), location.hash))

export function FeedScreen({ ctx }) {
  const { vault, account } = ctx
  const follows = account.follows
  const me = ctx.session?.pubkey
  const relays = uniq([...account.relays.read, ...DEFAULT_RELAYS])
  // Following reads your relays and each follow's own outboxes (W-O1), not the defaults on top (feed-outbox-plan.js).
  const followRelays = followingRelays(account)
  const outboxes = () => sharedFollowingPlan({ me, vault, follows, relays: followRelays })
  const [notes, setNotes] = useState(null)
  // How many of the notes to draw (Spec 2): the list in memory is capped at MAX_NOTES and the DOM at this window, which
  // grows in DRAW_NOTES steps as the reader nears the bottom (feed-window.js).
  const [drawCount, setDrawCount] = useState(DRAW_NOTES)
  const [status, setStatus] = useState("")
  const [syncing, setSyncing] = useState(false)
  // { n } after each failed Following sync in a row, null after a good one: an empty feed then tries again (FeedRetry).
  const [failed, setFailed] = useState(null)
  const failedAgain = () => setFailed(f => ({ n: (f?.n ?? 0) + 1 }))
  const { blocked, privateNote } = useBlocks(ctx)
  const gate = useGateWeb(ctx, blocked)
  const [choice, setChoice] = useState(() => withRelays(pickedChoice(), me))
  const [strange, setStrange] = useState(() => heldNotes(withRelays(pickedChoice(), me)))
  // Expanded / Threaded, one per feed (FeedView+Layout). Re-read when the feed changes.
  const [layouts, setLayouts] = useState({})
  const layout = layouts[choice.mode] ?? loadLayout(choice.mode)
  // Replies, Reposts and Auto-load (FeedView+ToolbarMenu), for every feed of notes.
  // A saved Compact View becomes expanded, which starts with Replies off (once: the rewrite is saved).
  const [filters, setFilters] = useState(() => {
    const f = loadFilters()
    if (!migrateCondensedLayouts()) return f
    const off = { ...f, replies: false }
    saveFilters(off)
    return off
  })
  const changeFilters = f => { saveFilters(f); setFilters(f) }
  // Settings › Feed flips the same switches; a Feed kept mounted behind it takes them at once.
  useEffect(() => onFilters(() => setFilters(loadFilters())), [])
  const cycleLayout = () => {
    const l = nextLayout(layout)
    saveLayout(choice.mode, l)
    setLayouts({ ...layouts, [choice.mode]: l })
    // Expanded starts with Replies off, threaded with them on; the Replies switch can still flip them.
    const next = layoutFilters(l, filters)
    if (next !== filters) changeFilters(next)
  }
  // New notes a background sync found, held behind the pill until it is tapped (or loaded at once with Auto-load).
  const [pending, setPending] = useState([])
  // The same for Global, Hashtag, Discover (live, net/feed-live.js) and Popular (ranked again): held in memory, as their
  // notes are, and dropped on a switch. Popular's tap shows the whole new ranking (`popularNext`).
  const [strangePending, setStrangePending] = useState([])
  const popularNext = useRef(null)
  const popularScores = useRef(new Map()) // note id -> its Popular score (net/popular.js), for the rank line
  const [audience, setAudience] = useState("all") // Popular from (net/popular.js AUDIENCES), this visit only
  const [ranks, setRanks] = useState(false) // Popular's rank line, off as on the iPhone
  const [shieldAsk, setShieldAsk] = useState(null) // Global's Everyone: "warn" | "lock" while asking
  // Older: "" | "busy" | "end" | an error message. One load at a time; a feed switch starts over.
  const [olderState, setOlderState] = useState("")
  // A reader (Articles, Live, …) draws its own list under the picker; the notes below are not loaded for it.
  const Reader = readerFor(choice.mode)?.Screen
  // `following`: read from Haven /feed (Following, and Media on Following). Media on Global is a stranger feed.
  const following = readsHaven(choice), media = choice.mode === "media", popular = choice.mode === "popular"
  // Catch Up (net/catchup.js): one picked page of each follow's latest post, so like Popular it has no Older or stream.
  const catchup = choice.mode === "catchup"
  // Underrated (net/underrated.js): one ranked page like Popular's, ranked again while on screen; empty says why.
  const underrated = choice.mode === "underrated", ranked = popular || underrated
  const underratedWhy = useRef("")
  // A hashtag under the Everyone lock (fewer than 5 follows) opens screened, not empty (net/feeds.js screenedHashtag).
  const hashtagScreened = c => c.mode === "hashtag" && everyoneLocked(follows, me)
  // Global, Media on Global, Popular and Discover are all read through your web of trust, so they wait for your follows;
  // Catch Up is your follows' posts, so it waits for them too.
  const global = globalLike(choice), discover = choice.mode === "discovery", needsWeb = ranked || catchup || global || discover || choice.mode === "relays"
  // Discover's network (net/discover.js), worked out once per follow list and kept for Older: { key, people }.
  const network = useRef(null)
  const discoverPeople = async () => {
    const key = `${me}:${follows.length}:${blocked.size}`
    if (network.current?.key !== key || !network.current.people.length) network.current = { key, people: await discoverNetwork(me, follows, { blocked }) }
    return network.current.people
  }
  const page = media ? MEDIA_PAGE : PAGE
  // A sync started on Following reloads when it ends, maybe after a switch to Media: it reads with the page size
  // and note count of the feed shown then, not of the render that started it.
  const shownNow = useRef({})
  shownNow.current = { page, have: notes?.length ?? 0 }
  // One number per feed shown: picking a feed or starting a stranger load bumps it, and work started under an older
  // number (a Following sync, a Global page) no longer writes the status line.
  const seq = useRef(0)
  // The newest note this screen has ever shown, and what the ceiling has dropped off the top since (feed-window.js
  // trimmedTop): once "Older" has trimmed the top, a reload's page is newer than the list's own top, and without this
  // the whole page would go back in above the reader and push them down by every page they had scrolled past.
  const seenTop = useRef(0)
  const trimmed = useRef(null)
  // Older under way (an object of its own, null when none) and where the feed ends (net/feed-end.js).
  const olderBusy = useRef(null), end = useRef(feedEnd())
  const freshOlder = () => { olderBusy.current = null; end.current = feedEnd(); setOlderState("") }
  const pick = c => { c = withRelays(withScope(c), me); seq.current++; seenTop.current = 0; trimmed.current = null; saveChoice(c); setChoice(c); setStrange(heldNotes(c)); setStrangePending([]); setStatus(""); freshOlder() }
  // Media's Following / Global buttons (FeedView+Toolbar.swift).
  const pickScope = scope => { if (scope !== choice.scope) { saveMediaScope(scope); pick({ ...choice, scope }) } }
  const sayer = () => statusGate(seq, setStatus)
  // More feeds (EditFeeds): the picker's order and its starred feeds. Unstarring the feed you're on leaves you on it.
  const [menu, setMenu] = useState(loadMenu)
  const [editing, setEditing] = useState(false)
  const [dashboard, setDashboard] = useState(false) // the Feed Dashboard sheet (components/FeedDashboard.jsx)
  const changeMenu = m => {
    saveMenu(m, FEEDS)
    setMenu(m)
  }
  // A #tag link (NoteText) opens that tag's feed, from any screen, and a rail favourite its feed, relay or list; the
  // Feed may already be up behind it (desktop). A list's people are read first, then its notes.
  useEffect(() => {
    if (!globalThis.location) return
    const take = () => {
      // The dock's More feeds row (#/feed?feeds=more) opens the full list.
      if (moreFeedsLink(location.hash)) { setEditing(true); dropTag() }
      const c = linkChoice(location.hash, FEED_IDS)
      if (!c) return
      pick(c); dropTag()
      // Taken only while that list is still the feed shown (a load bumps seq, so the feed's key is what's compared).
      if (c.mode === "list") resolveList(ctx, c).then(full => { if (keyNow.current === feedKey(c)) pick(full) }).catch(() => {})
    }
    take()
    addEventListener("hashchange", take)
    return () => removeEventListener("hashchange", take)
  }, [])

  // A sync reloads what Haven has without rebuilding the list. It used to replace it (`setNotes(read)`): every card
  // above the reader was thrown away and drawn again on each reload and the page jumped (145 px measured). What is
  // already on screen keeps its note object and its row; only the notes not shown yet go in, each at its own place by
  // time, through the same anchored path the live notes use (`putIn`), and the read is clamped at the ceiling so its
  // cost stops growing (feed-window.js readLimit, mergeReload). `all`: a sync saved notes, and a late relay's can sit
  // anywhere in the list, so read as far down as the list may go. `top`: the first page alone, while a sync still runs.
  const reload = async ({ all = false, top = false } = {}) => {
    const read = await readFeed(vault, follows, { limit: all ? MAX_NOTES : top ? shownNow.current.page : readLimit(shownNow.current.page, shownNow.current.have) })
    const prev = notesNow.current
    setPending([])
    if (!prev?.length) {
      setNotes(capNotes(read))
      seenTop.current = Math.max(seenTop.current, read[0]?.created_at ?? 0)
      trimmed.current = null
      return read
    }
    const cut = trimmed.current
    // The note the reader is on, taken before the list changes: it decides which end the ceiling gives way at, and it is
    // the row the anchor below puts back (`stay.current` is only set on the putIn path, which is not the only one).
    const spot = readingSpot(screen.current, feedScroller(screen.current))
    const merged = mergeReload(prev, read, { max: MAX_NOTES, protect: spot?.id, trimmed: cut })
    // What is on screen, not what was read: a note the ceiling had to drop (the reader is at the bottom, so the
    // newest gives way) must still count as new on the next reload rather than be forgotten for good.
    if (merged.cutTop) trimmed.current = trimmedTop(cut, merged.notes, seenTop.current)
    seenTop.current = Math.max(seenTop.current, merged.notes[0]?.created_at ?? 0)
    // Late notes can go in above the reader: draw past the row they are on, so it and the page below it are still there.
    const at = spot ? merged.notes.findIndex(n => n.id === spot.id) : -1
    if (at >= 0) setDrawCount(n => Math.max(n, at + 1 + KEEP_BELOW))
    // New notes go in through putIn, which records the row the reader is on before the list changes (feed-stay.js).
    // A merge that only moved rows (the ceiling trimmed the top because the reader is at the bottom) is anchored the
    // same way: without a spot, those rows going would shift the reader by their height.
    if (merged.fresh.length) putIn(merged.fresh, () => setNotes(p => mergeReload(p, read, { max: MAX_NOTES, protect: stay.current?.id, trimmed: cut }).notes))
    else if (merged.changed) putIn([], () => setNotes(merged.notes))
    return read
  }
  // `have`: how many notes are on screen, when the caller has just read them (the render that shows them may not have run).
  const sync = async ({ have } = {}) => {
    // No follow list yet (still loading, or nobody followed): there is nothing to sync, so nothing is "up to date".
    const say = sayer()
    if (!follows.length) return say("")
    if (!navigator.onLine) { failedAgain(); return say("Offline: showing your saved feed") }
    // Counting follows only while the feed is still filling (nothing shown yet, or a first sign-in's fill): once notes
    // show, a sync is just a check for newer ones.
    const filling = !(have ?? shownNow.current.have) || !!backgroundFill()
    say(filling ? "Syncing…" : "Checking for new notes…")
    setSyncing(true)
    // Show notes as each chunk of follows lands, not after the last one. One read at a time, so an older read can't
    // land after a newer one, and at most one waiting: each read is of every follow, and a queue of one per answer
    // kept a first sync's screen busy ~20 s after the last note was saved.
    let shown = Promise.resolve(), seen = 0, waiting = false, ended = false
    const show = () => {
      if (waiting) return
      waiting = true
      shown = shown.then(() => { waiting = false; return reload({ top: !ended }) })
    }
    // Every follow read and only a slow relay left (syncFeed's `read`): the line says so, and what that relay still
    // brings goes in as it lands. Once ended, a newer sync may own the line and the spinner.
    const end = n => {
      ended = true
      markSynced(me, follows)
      setFailed(null)
      setSyncing(false)
      say(n ? `${n} notes saved to your vault` : "Up to date")
    }
    try {
      const onProgress = p => {
        if (ended) {}
        else if (p.read) { end(p.stored); shown = shown.then(() => reload({ all: p.stored > 0 })).catch(() => {}) }
        else if (filling) say(`Syncing ${p.done}/${p.of} follows · ${p.stored} saved`)
        if (p.stored > seen) { seen = p.stored; show() }
      }
      // A first sign-in opens on the first page while its fill carries on: draw from that one, don't start another.
      const fill = backgroundFill()
      const n = await (fill ? fill.join(onProgress) : syncFeed(vault, follows, followRelays, { onProgress, outboxes, me }))
      await shown
      if (!ended) end(n)
      await reload({ all: n > 0 })
    } catch (e) {
      if (ended) return
      failedAgain()
      // An empty feed says it in its own box, with Try again (FeedFailedEmpty); with notes on screen the line stays.
      say(shownNow.current.have ? `Sync failed (${e?.message ?? e}): showing your saved feed` : "")
    }
    finally { if (!ended) setSyncing(false) }
  }
  // Older, once at a time: it says when there is nothing older, and a failure leaves a Try again rather than a stuck line.
  // `load` -> { added, asked, failed }: the notes the page had, and how many relays were asked and didn't answer.
  const runOlder = async load => {
    if (olderBusy.current) return
    const run = olderBusy.current = {}, mine = () => olderBusy.current === run
    const say = s => { if (mine()) { olderBusy.current = null; setOlderState(s) } } // the feed was switched: not its line any more
    setOlderState("busy")
    try {
      const got = await load()
      if (!got) return say("") // overtaken by a newer load
      if (!got.added && !navigator.onLine) return say(OFFLINE)
      const { state, wait } = end.current.page(got)
      if (wait) await new Promise(r => setTimeout(r, wait))
      say(state)
    } catch (e) { say(String(e?.message ?? e)) }
  }
  // Back online, an Older that failed is asked again when it is in view, as on a scroll.
  useEffect(() => {
    if (!olderState || olderState === "busy" || olderState === "end" || !globalThis.addEventListener) return
    const on = () => setOlderState("")
    addEventListener("online", on)
    return () => removeEventListener("online", on)
  }, [olderState])
  // Older from the network every time, each relay from its own scroll-back point (net/feed-older.js), not only when
  // the vault is thin. A full page already in the vault shows at once and the network fills behind it.
  const olderAt = useRef(olderPoints())
  const older = () => runOlder(async () => {
    const until = notes.at(-1)?.created_at - 1
    let more = await readFeed(vault, follows, { limit: page, until })
    const count = { asked: 0, failed: 0 }
    if (navigator.onLine) {
      const fill = outboxes().then(plan => fetchOlder({ vault, follows, relays: followRelays, plan, until, points: olderAt.current, count }))
      if (more.length < page) { await fill.catch(() => { count.asked = count.failed = 1 }); more = await readFeed(vault, follows, { limit: page, until }) }
      else fill.catch(() => {})
    }
    // Older joins at the bottom, so the ceiling trims the newest (feed-window.js capOlder): the page just read stays,
    // and the next `until` moves on. Capping the head here dropped exactly the page Older had fetched, every time (D1).
    // The rows dropped above the reader would pull the page up by their height, so once the head goes the note being
    // read is pinned where it is (stay, the list's layout effect), as the Global and Hashtag Older does.
    const spot = readingSpot(screen.current, feedScroller(screen.current))
    setNotes(prev => {
      const all = capOlder([...(prev ?? []), ...more.filter(m => !prev?.some(n => n.id === m.id))], MAX_NOTES, { protect: spot?.id })
      if (spot && all.length && all[0].id !== prev?.[0]?.id) stay.current = spot
      if (all.length && prev?.length && all[0].id !== prev[0].id) trimmed.current = trimmedTop(trimmed.current, all, Math.max(seenTop.current, prev[0].created_at))
      return all
    })
    return { added: more.length, ...count }
  })
  // While the Feed is on screen, the follows' new notes arrive live (net/feed-live.js), are saved to /feed and either go
  // straight in (Auto-load on: the iPhone's) or wait behind the pill (Auto-load off, Logen 2026-11-10). With Auto-load on
  // the list never moves under the reader: below the top the post being read is held at its height
  // (components/feed-stay.js, Logen 2026-11-04). A dropped subscription opens again and syncs what it missed.
  const notesNow = useRef(notes)
  notesNow.current = notes
  // The switches as they are now, for the watch above: turning Auto-load off must not re-open the subscription.
  const filtersNow = useRef(filters)
  filtersNow.current = filters
  // The Feed's <main>, to find what it scrolls in: its pane on the desktop layout, the window on the phone
  // (FeedExtras feedScroller). Auto-load and the pill read that, not always the window (desktop, Logen 2026-11-03).
  const screen = useRef(null)
  // The post being read when new notes went in below the top: held at its height once they are drawn.
  const stay = useRef(null)
  useLayoutEffect(() => {
    const spot = stay.current
    stay.current = null
    if (spot) holdSpot(screen.current, feedScroller(screen.current), spot)
    // Any list change resizes <main> (an "Older" page, a trim), which wakes the ResizeObserver of every live pin — the
    // one just made here and any older one still inside its 5 s. Re-point them all at the row the reader is on now, or an
    // older pin re-applies a spot they have left and drags them back: growing below must move nobody (R4).
    rebasePins(screen.current, feedScroller(screen.current))
  }, [notes, strange])
  // seenTop only ever moves forward, whatever path put the notes on screen (a live note, "Older", a reload): it must
  // not come back down when the ceiling drops the newest notes off the top.
  useLayoutEffect(() => { const top = notes?.[0]?.created_at; if (top) seenTop.current = Math.max(seenTop.current, top) }, [notes])
  useEffect(() => {
    if (!following || !follows.length) return
    // `batch`, `unsaved`: notes Haven didn't save (net/feed-live.js), shown from memory beside what /feed has.
    const show = async (batch = [], { unsaved = false, saved = 0 } = {}) => {
      if (!notesNow.current) return // the first read is still coming and will have them
      // A live batch is already the follows' feed kinds (watchFollowing keeps only those) and is saved: it goes in as
      // it is, without reading Haven's page again per note (Feed perf review 11-27, #2). A catch-up (no batch) reads.
      const read = batch.length ? [] : await readFeed(vault, follows, { limit: saved ? MAX_NOTES : PAGE }).catch(e => { if (unsaved) return []; throw e })
      // A note the subscription just handed us is new to this screen whatever its `created_at` (freshNotes): relays
      // deliver late and a sender's clock can be behind. What a page read back brings goes in unless it is shown already
      // or the ceiling trimmed it off the top.
      const fresh = freshNotes({ list: notesNow.current, read, live: batch, trimmed: trimmed.current })
      if (!fresh.length) return
      const pane = feedScroller(screen.current)
      if (!holdBehindPill({ autoLoad: filtersNow.current.autoLoad, scrollTop: scrollTopOf(pane), postOpen: feedPostOpen() })) {
        stay.current = scrollTopOf(pane) < AT_TOP_PX ? null : readingSpot(screen.current, pane)
        setNotes(prev => insertNotes(prev, fresh, { protect: stay.current?.id }))
      } else setPending(prev => insertNotes(prev, fresh))
    }
    const catchUp = async () => {
      if (!navigator.onLine) return
      try { const saved = await syncFeed(vault, follows, followRelays, { outboxes, me }); markSynced(me, follows); await show([], { saved }) } catch {}
    }
    const close = watchFollowing({ vault, follows, relays: followRelays, outboxes: outboxes(), since: Math.floor(Date.now() / 1000) - LIVE_SINCE_S,
      onNotes: (evs, o) => show(evs, o).catch(() => {}), onReopen: catchUp })
    globalThis.addEventListener?.("online", catchUp)
    return () => { close(); globalThis.removeEventListener?.("online", catchUp) }
  }, [following, follows.length])
  // New notes go in on their own with Auto-load on, as in other Nostr clients (Logen 2026-11-04). Below the top the
  // post being read is held at its height (components/feed-stay.js). Scrolled down with a post open in place they wait,
  // and go in once it closes or the reader is back at the top: at the top the pill never shows with Auto-load on
  // (Logen 2026-11-28, holdBehindPill). Auto-load off leaves them
  // behind the pill until it is tapped (Logen 2026-11-10). The other feeds' live notes always go in (putIn above).
  const putIn = (fresh, set) => {
    const pane = feedScroller(screen.current)
    stay.current = scrollTopOf(pane) < AT_TOP_PX ? null : readingSpot(screen.current, pane)
    set(fresh)
  }
  useEffect(() => {
    if (!pending.length && !strangePending.length) return
    let timer = null
    const tryIn = () => {
      const autoLoad = !following || filtersNow.current.autoLoad
      if (!autoLoad) return // the pill holds them
      // Scrolled down with a post open in place: wait (and look again). At the top they go in (Logen 2026-11-28).
      if (holdBehindPill({ autoLoad, scrollTop: scrollTopOf(feedScroller(screen.current)), postOpen: feedPostOpen() })) { timer = setTimeout(tryIn, OPEN_RETRY_MS); return }
      if (following && pending.length) putIn(pending, fresh => { setNotes(prev => insertNotes(prev, fresh, { protect: stay.current?.id })); setPending([]) })
      else if (!following && strangePending.length) putIn(strangePending, () => showStrangePending())
    }
    tryIn()
    return () => clearTimeout(timer)
  }, [pending, strangePending, following, filters.autoLoad])

  // New posts on Global, Hashtag and Discover: their filters stay open from the first page on (the iPhone keeps its feed
  // REQ open) and what comes in goes in on its own (putIn above). Nothing is saved.
  const strangeNow = useRef(strange)
  strangeNow.current = strange
  const keyNow = useRef("")
  keyNow.current = feedKey(choice)
  const holdNew = (key, evs) => {
    if (key !== keyNow.current) return
    const fresh = newerNotes(strangeNow.current ?? [], evs)
    if (fresh.length) setStrangePending(prev => newerNotes([], [...fresh, ...prev.filter(p => !fresh.some(f => f.id === p.id))]))
  }
  useEffect(() => {
    if (Reader || following || ranked || catchup || strange === null || !navigator.onLine) return
    const c = choice, key = feedKey(c)
    let close = () => {}, live = true
    ;(async () => {
      const trust = trustScoped(c) ? await globalTrust(me, follows) : null
      const network = c.mode === "discovery" ? await discoverPeople() : null
      // Screened hashtag pages (a new account) take new posts on the next load: each needs its author's follow count.
      const filters = hashtagScreened(c) ? [] : liveFilters(c, { trust, network })
      if (!live || !filters.length) return
      close = watchLive({ filters, relays: feedRelays(c, account.relays.read), keep: ev => liveKeeps(c, ev, { trust, network }), onNotes: evs => holdNew(key, evs) })
    })().catch(() => {})
    return () => { live = false; close() }
  }, [feedKey(choice), strange !== null, follows.length])
  // While the Relays feed is shown, the Post buttons open Compose for its relays only (net/relays-feed.js).
  useEffect(() => {
    setComposeRelays(choice.mode === "relays" ? choice.relays : null)
    return () => setComposeRelays(null)
  }, [feedKey(choice)])
  // Popular and Underrated are one ranked page, not a stream: each is ranked again every POPULAR_RECHECK_MS while it is
  // on screen, and when notes have joined the ranking the new ranking goes in on its own (putIn above).
  useEffect(() => {
    if (!ranked || strange === null || !follows.length) return
    const mode = choice.mode
    const t = setInterval(async () => {
      if (document.hidden || !navigator.onLine) return
      try {
        const got = await (mode === "popular" ? fetchPopular : fetchUnderrated)({ me, follows, relays, vault, blocked, ctx })
        const next = got.notes
        if (keyNow.current !== mode) return
        if (mode === "popular") popularScores.current = got.scores
        else underratedWhy.current = got.reason
        const shownIds = new Set((strangeNow.current ?? []).map(n => n.id))
        const joined = next.filter(n => !shownIds.has(n.id))
        popularNext.current = next
        setStrangePending(joined)
      } catch {}
    }, POPULAR_RECHECK_MS)
    t.unref?.() // node (the tests) only: a timer must not keep the process up
    return () => clearInterval(t)
  }, [ranked, choice.mode, strange !== null, follows.length])
  const showStrangePending = () => {
    // New posts go in on top, so past the ceiling the oldest give way (capNotes), or the bottom would sit undrawn.
    const all = ranked && popularNext.current ? popularNext.current : capNotes(mergePage(strangePending, strange ?? []))
    popularNext.current = null
    holdNotes(choice, all)
    setStrange(all)
    setStrangePending([])
  }
  // The pill's tap: what was held goes in and the reader is taken to it (the iPhone's "N New Posts").
  const showPending = () => {
    setNotes(prev => insertNotes(prev, pending))
    setPending([])
    scrollToTop(feedScroller(screen.current))
  }

  // Global, Hashtag and Popular. Each load is for one feed: once the picker has moved on, a late answer is dropped.
  const loadStrange = async (c, until) => {
    const n = ++seq.current
    if (c.mode === "hashtag" && !c.tag) return setStatus("")
    if (c.mode === "relays" && !c.relays?.length) return setStatus("")
    if (c.mode === "list" && !c.authors) return setStatus("Reading the list…")
    if ((c.mode === "popular" || c.mode === "underrated" || c.mode === "catchup" || globalLike(c) || c.mode === "discovery" || c.mode === "relays") && !follows.length) return setStatus("")
    const count = until ? countedQuery() : null // an Older page says which relays answered
    const asks = { until, ...(count ? { query: count.query } : {}) }
    if (!navigator.onLine) {
      if (until) throw new Error(OFFLINE)
      return setStatus(`Offline: ${FEEDS.find(f => f.id === c.mode)?.label ?? c.label ?? "this feed"} needs the network`)
    }
    setStatus(until ? "Fetching older notes…" : c.mode === "popular" ? "Ranking the last day's likes, reposts and zaps…"
      : c.mode === "discovery" && !network.current ? "Finding the people your follows follow…"
      : c.mode === "catchup" ? "Finding each follow's latest post…"
      : c.mode === "underrated" ? "Looking one step out for notes that did well for their author…" : "Loading…")
    let why = "" // Underrated's empty reason, kept only if this load is still the feed's
    try {
      const page = c.mode === "popular"
        ? await fetchPopular({ me: ctx.session?.pubkey, follows, relays, vault, blocked, ctx }).then(got => { popularScores.current = got.scores; return got.notes })
        : c.mode === "catchup" ? await fetchCatchUp({ follows, relays, vault })
        : c.mode === "underrated" ? await fetchUnderrated({ me: ctx.session?.pubkey, follows, relays, vault, blocked, ctx }).then(got => { why = got.reason; return got.notes })
        : c.mode === "discovery" ? await fetchDiscover(await discoverPeople(), account.relays.read, asks)
        : await fetchStrangerFeed(c, account.relays.read, { ...asks, limit: c.mode === "media" ? MEDIA_PAGE : PAGE, trust: trustScoped(c) ? await globalTrust(ctx.session?.pubkey, follows) : null,
          // Under the Everyone lock a hashtag opens screened (feeds.js screenedHashtag), so a new account can find people.
          screened: hashtagScreened(c), follows })
      if (n !== seq.current) return
      if (c.mode === "underrated") underratedWhy.current = why
      // Older joins at the bottom, so past the ceiling the newest give way (feed-window.js capOlder), as Following's
      // Older does. Uncapped, this list grew past MAX_NOTES while the draw window stops there: Older kept fetching pages
      // nobody could see, until "No older notes" sat under note 500. The rows dropped above the reader would pull the
      // page up, so the note being read is pinned where it is (stay, the list's layout effect).
      const spot = until ? readingSpot(screen.current, feedScroller(screen.current)) : null
      const all = until ? capOlder(mergePage(heldNotes(c) ?? [], page), MAX_NOTES, { protect: spot?.id }) : page
      if (spot && all.length && all[0].id !== (heldNotes(c) ?? [])[0]?.id) stay.current = spot
      holdNotes(c, all)
      setStrange(all)
      if (!until) { setStrangePending([]); freshOlder() } // a fresh first page has them, and an end of its own
      setStatus("")
      return { added: page.length, asked: count?.asked, failed: count?.failed }
    } catch (e) {
      if (n !== seq.current) return
      if (c.mode === "underrated") underratedWhy.current = "" // not the last load's reason
      if (until) { setStatus(""); throw e } // Older's own line says it, with Try again
      setStatus(`Couldn't load (${e?.message ?? e})`)
    }
  }

  // Back on the Feed soon after a sync (from another screen, or a reload): show Haven's notes and ask nothing; the
  // background sync and Refresh bring newer ones. An empty Haven (signed out and in again: sign-out wiped it) syncs.
  // Settings › Feed › Reload Feed asked for one (net/feed-reload.js): sync from the relays even when one just ran.
  useEffect(() => { if (following) { const asked = takeFeedReload(); reload().then(read => (read.length > 0 && syncedRecently(me, follows) && !asked ? undefined : sync({ have: read.length }))) } }, [follows.length, following])
  // Following and Media share the notes read from /feed; Media reads a bigger page, so switching to it reads again.
  useEffect(() => { if (following && notes) reload() }, [media])
  useEffect(() => { if (!Reader && !following && !heldNotes(choice)) loadStrange(choice) }, [feedKey(choice), needsWeb && follows.length > 0])
  useEffect(() => {
    if (following && notes?.length) fetchProfiles(vault, noteAuthors(notes), relays).catch(() => {})
  }, [notes, following])
  useEffect(() => {
    if (!following && strange?.length) fetchProfiles(vault, noteAuthors(strange), account.relays.read, { save: false }).catch(() => {})
  }, [strange, following])

  // No Refresh button (Logen 2026-11-04): new notes come in on their own. A pull down from the top on the phone and the
  // Feed tab tapped at the top still look again, as in other Nostr clients.
  // An empty Discover (no follow lists came back yet) asks again on its own while it is on screen.
  useEffect(() => {
    if (!discover || strange === null || strange.length || !follows.length) return
    const t = setInterval(() => { if (!document.hidden && navigator.onLine) loadStrange(choice) }, EMPTY_RETRY_MS)
    t.unref?.()
    return () => clearInterval(t)
  }, [discover, strange?.length ?? -1, follows.length, feedKey(choice)])
  const refresh = () => (Reader ? null : following ? sync() : loadStrange(choice))
  const refreshNow = useRef(refresh)
  refreshNow.current = refresh
  const pull = usePullToRefresh(() => refreshNow.current(), { enabled: !Reader })
  useFeedRetry({ failed, have: notes?.length ?? 0, follows: follows.length, enabled: following, retry: () => refreshNow.current() })
  useEffect(() => { if (following && notes?.length) markFeedShown() }, [following, !!notes?.length])
  useEffect(() => {
    if (!globalThis.addEventListener) return
    const on = () => { takeFeedReload(); refreshNow.current() }
    addEventListener("nv:feed-refresh", on)
    return () => removeEventListener("nv:feed-refresh", on)
  }, [])

  // Blocked people's notes stay where they are and are only left out here, so unblocking brings them back.
  const list = following ? notes : strange
  const threaded = layout === "threaded" && hasLayouts(choice.mode)
  const followSet = new Set(follows)
  // Every note drawn is judged once by the web-of-trust gate (net/feed-gate.js): outside ones fold, blocked ones go.
  const reach = feedReach(choice)
  // Media draws tiles, not rows, so it has no "Hidden: muted word" row: a note a muted word hides is left out there.
  const gated = gateFeed(list && (media ? list : applyFilters(popular ? list.filter(n => audienceKeeps(n, audience, followSet)) : list, filters, { threaded })), gate, { reach, dropWordHidden: media })
  const shown = gated.shown, outside = media ? [] : gated.outside
  // What the pill holds: the notes a sync or a live watch brought that are not on screen yet (Auto-load off, or a post
  // open in place). Media shows no pill, as before.
  const newCount = media ? 0 : gateFeed(applyFilters(following ? pending : strangePending, filters, { threaded }), gate, { reach }).shown.length
  // What is drawn: at most the window (feed-window.js). The whole list stays in memory under the ceiling; only this
  // many cards are in the DOM.
  const drawn = shown ? drawNotes(shown, drawCount, shown.length) : shown // the list is under the ceiling already, but for the row being read
  // The window grows as the reader nears the bottom of what is drawn (below, and in the effect after it), so the DOM
  // stops at DRAW_NOTES · 41 nodes a card rather than 1,000 cards' worth.
  const windowNow = useRef({ drawn: 0, total: 0 })
  windowNow.current = { drawn: drawn?.length ?? 0, total: shown?.length ?? 0 }
  const growWindow = () => {
    const { drawn: have, total } = windowNow.current
    if (have >= total) return
    const pane = feedScroller(screen.current)
    const el = pane ?? globalThis.document?.scrollingElement ?? globalThis.document?.documentElement
    if (!el?.scrollHeight) return // no layout yet: the next draw asks again
    const gap = el.scrollHeight - tapRoomHeight(screen.current) - (scrollTopOf(pane) + (pane ? pane.clientHeight : globalThis.innerHeight ?? 0))
    if (gap > GROW_PX) return
    // R4: this growth resizes <main>, which wakes the ResizeObserver of any live putIn/holdSpot pin (a sync prepend, a
    // live note). Re-point those pins at the row the reader is on now first, so none of them re-applies a spot the reader
    // has left: growing the window must never move them (feed-stay.js rebasePins).
    rebasePins(screen.current, pane)
    setDrawCount(n => nextDraw(n, total, DRAW_NOTES, total))
  }
  const growNow = useRef(growWindow)
  growNow.current = growWindow
  // D2: not only on a scroll. At exactly a window's worth of notes the page cannot scroll any further, so no scroll
  // event ever comes and the list would stop at DRAW_NOTES for good; every draw asks again.
  useEffect(() => { growNow.current() }, [drawn?.length, shown?.length])
  useEffect(() => {
    if (!globalThis.addEventListener) return
    let raf = 0
    const grow = () => growNow.current() // after a move, not in it: more posts drawn would hold up its frames
    // Scroll events do not bubble: capture gets the desktop pane's too (FeedExtras feedScroller).
    const onScroll = () => { if (!raf) raf = requestAnimationFrame(() => { raf = 0; settled(grow) }) }
    addEventListener("scroll", onScroll, { capture: true, passive: true })
    return () => { removeEventListener("scroll", onScroll, { capture: true }); cancelAnimationFrame(raf) }
  }, [])
  // A feed switch starts the window over; Back from a thread opens it wide enough to hold the note the reader was on
  // (feed-tap.js pins by note id, and a note that is not drawn cannot be pinned: the reader would land at the top).
  const spotKey = `${feedKey(choice)}:${layout}`
  useEffect(() => { setDrawCount(DRAW_NOTES) }, [spotKey])
  useEffect(() => {
    const spot = savedFeedSpot(spotKey)
    if (!spot || !shown) return
    const i = shown.findIndex(n => n.id === spot.id)
    if (i >= 0) setDrawCount(n => Math.max(n, Math.min(MAX_NOTES, i + 1)))
  }, [spotKey, shown?.length])
  // "🔥 #3 · 1.2k" above each scored note while ranks are on, numbered in the order shown (PopularRanking).
  const rankMap = popular && ranks && shown ? popularRanks(shown.map(n => n.id), popularScores.current) : null
  const rankOf = rankMap ? id => (rankMap.has(id) ? { rank: rankMap.get(id), score: popularScores.current.get(id) } : null) : null
  // Global's shield: off at once; on behind the phone's warning, or the lock while too few are followed.
  const flipShield = () => {
    if (choice.everyone) { setEveryone(false); pick({ ...choice, everyone: false }) }
    else setShieldAsk(everyoneLocked(follows, ctx.session?.pubkey) ? "lock" : "warn")
  }
  const proceedEveryone = () => { setShieldAsk(null); setEveryone(true); pick({ ...choice, everyone: true }) }
  const tiles = media && drawn && mediaTiles(drawn.filter(n => n.kind === 1 || n.kind === 6)) // notes, as the iPhone's grid
  // Back from a thread finds the list where it was left (the phone layout draws the Feed again).
  useFeedSpot(spotKey, !!drawn?.length)
  // Off-screen expanded cards skip their drawing once measured (paint 1.7 -> 0.35 s per 10 s of scroll, perf review 11-18).
  useCardSizes(screen, !Reader && !media && layout === "expanded")
  // The same toggles the old Feed options menu offered: Auto-load on Following, Replies off on Global only (the iPhone
  // shows them on a threaded feed too, and the switch filters there as well).
  // By person draws Following's notes grouped, so it takes Following's Reposts switch (issue #3977).
  const toggles = choice.mode === "byperson" ? ["reposts"] : Reader || !hasLayouts(choice.mode) ? []
    : [following && "autoLoad", "reposts", !global && "replies"].filter(Boolean)
  return (
    <main class="screen" ref={screen}>
      <header class="screen-head feed-head">
        <FeedModeMenu feeds={visibleFeeds(FEEDS, menu)} all={FEEDS} choice={choice} onPick={pick} onEdit={() => setEditing(true)} onDashboard={() => setDashboard(true)} />
        <FeedToolbar layout={!Reader && hasLayouts(choice.mode) ? layout : null} onCycleLayout={cycleLayout}
          filters={filters} onFilters={changeFilters} toggles={toggles}
          scope={media ? choice.scope : null} onScope={pickScope}
          shield={global ? { everyone: !!choice.everyone, locked: everyoneLocked(follows, ctx.session?.pubkey) } : null} onShield={flipShield}
          audience={popular ? audience : null} onAudience={setAudience} ranks={popular ? ranks : null} onRanks={() => setRanks(!ranks)} />
      </header>
      {global && choice.everyone && <EveryoneBanner onBack={flipShield} />}
      {shieldAsk && <EveryoneShieldDialog ask={shieldAsk} follows={follows} me={ctx.session?.pubkey} onProceed={proceedEveryone} onClose={() => setShieldAsk(null)} />}
      {dashboard && <FeedDashboard ctx={ctx} blocked={blocked} onPick={pick} onClose={() => setDashboard(false)} />}
      {editing && <EditFeeds feeds={FEEDS} menu={menu} onChange={changeMenu} onClose={() => setEditing(false)}
        current={choice.mode} onPick={mode => pick({ mode, tag: choice.tag })} />}
      {choice.mode === "hashtag" && <HashtagBox choice={choice} onPick={pick} />}
      {choice.mode === "relays" && <RelaysBar ctx={ctx} choice={choice} onPick={pick} />}
      <PullIndicator pull={pull} busy={syncing && pull > 0} />
      {Reader ? <Reader ctx={ctx} /> : <>
      {/* Always there, so the list doesn't move when "Syncing…" comes and goes. */}
      <div class="status-line keep">{status}</div>
      {me && <FirstPublishNote me={me} />}
      {hashtagScreened(choice) && <div class="status-line muted small">{SCREENED_LINE}</div>}
      {privateNote && !ctx.signer?.readOnly && <div class="status-line">Your private blocks weren't read ({privateNote}), so those people may still show.</div>}
      {newCount > 0 && <NewPostsPill count={newCount} onShow={following ? showPending : showStrangePending} />}
      {following
        ? !follows.length ? account.loaded ? <EmptyFollowing /> : <SkeletonRows label="Loading your follows…" />
          : notes === null ? <SkeletonRows label="Opening your vault…" />
          : !notes.length ? syncing ? <SkeletonRows label="Fetching notes from the people you follow…" />
            : failed ? <FeedFailedEmpty onRetry={() => sync()} busy={syncing} /> : <p class="empty">No notes saved yet.</p>
          : media ? <Media tiles={tiles} blockedAll={!shown.length} onOlder={older} olderState={olderState} />
          : <Notes shown={drawn} outside={outside} foldKey={feedKey(choice)} onOlder={older} olderState={olderState} layout={layout} fetchRoots={rootFetcher(vault, relays)} />
        : choice.mode === "hashtag" && !choice.tag ? <p class="empty">Type a hashtag to see notes tagged with it.</p>
          : choice.mode === "relays" && !choice.relays?.length ? <RelaysEmpty picked={false} />
          : choice.mode === "relays" && !follows.length ? <p class="empty">{account.loaded ? "The Relays feed shows people in your web of trust. Follow people to build it." : "Loading your follows…"}</p>
          : popular && !follows.length ? <p class="empty">{account.loaded ? "Popular counts what the people you follow, and the people they follow, liked. Follow someone first." : "Loading your follows…"}</p>
          : underrated && !follows.length ? <p class="empty">{account.loaded ? "Underrated shows people your follows follow and you don't. Follow someone first." : "Loading your follows…"}</p>
          : catchup && !follows.length ? <p class="empty">{account.loaded ? "Catch Up shows the latest post of each person you follow. Follow someone first." : "Loading your follows…"}</p>
          : global && !follows.length ? <p class="empty">{account.loaded ? "Follow people to build your web of trust" : "Loading your follows…"}</p>
          : discover && !follows.length ? account.loaded ? <DiscoverEmpty text="Follow more people on Nostr to build your extended network" />
            : <p class="empty">Loading your follows…</p>
          : strange === null ? navigator.onLine ? <SkeletonRows /> : <p class="empty">This feed needs the network.</p>
          : !strange.length && discover ? <DiscoverEmpty text={network.current?.people.length
              ? "No notes from your extended network on these relays yet." : "No follow lists came back from your relays yet. Asking again…"} />
          : media ? <Media tiles={tiles} blockedAll={!!strange.length && !shown.length}
              onOlder={() => runOlder(() => loadStrange(choice, strange.at(-1)?.created_at - 1))} olderState={olderState} />
          : !strange.length && choice.mode === "relays" ? <RelaysEmpty picked everyone={!!choice.everyone} onRetry={() => loadStrange(choice)} />
          : !strange.length && choice.mode === "list" && choice.authors && !choice.authors.length ? <p class="empty">This list has no one in it, or it didn't come back from your relays.</p>
          : !strange.length ? <p class="empty">{popular ? "Nothing popular in the last day yet: a note needs likes, reposts or zaps from three people your follows follow."
            : catchup ? "All caught up: nobody you follow has posted in the last two weeks."
            : underrated ? UNDERRATED_EMPTY[underratedWhy.current] ?? UNDERRATED_EMPTY.nothing_qualified : global && !choice.everyone ? "No notes from your web of trust on these relays yet." : "No notes found."}</p>
          : <Notes shown={drawn} outside={outside} foldKey={feedKey(choice)} memoryOnly layout={layout} keepFeedOrder rankOf={rankOf} fetchRoots={rootFetcher(vault, feedRelays(choice, account.relays.read), { save: false })}
              olderState={olderState} onOlder={ranked || catchup ? null : () => runOlder(() => loadStrange(choice, strange.at(-1)?.created_at - 1))} />}
      </>}
      <TapRoom />
    </main>
  )
}

/** The notes the gate let in, the folded "Outside your web" section (`outside`), then Older (none for Popular, which
 *  is one ranked page). When no loaded note is shown, say why above Older. `memoryOnly`: strangers' notes, so their
 *  cards write nothing to /feed. */
export function Notes({ shown, outside = [], foldKey = "", onOlder, olderState, memoryOnly = false, layout = "expanded", keepFeedOrder = false, fetchRoots, rankOf = null }) {
  return <>
    {shown.length ? <FeedRows notes={shown} layout={layout} memoryOnly={memoryOnly} keepFeedOrder={keepFeedOrder} fetchRoots={fetchRoots} rankOf={rankOf} />
      : <p class="empty">{outside.length ? "Every note loaded here is from outside your web." : "Every note loaded here is from someone you blocked."}</p>}
    <OutsideFold count={outside.length} resetKey={foldKey} underPost>
      <FeedRows notes={outside} layout={layout} memoryOnly keepFeedOrder={keepFeedOrder} fetchRoots={fetchRoots} />
    </OutsideFold>
    {onOlder && <OlderButton onOlder={onOlder} state={olderState} />}
  </>
}

/** The Media grid, then Older. Most notes have none, so an empty grid says why and still offers Older. */
export function Media({ tiles, blockedAll, onOlder, olderState }) {
  return <>
    {tiles.length ? <MediaGrid tiles={tiles} />
      : <p class="empty">{blockedAll ? "Every note loaded here is from someone you blocked." : "No photos or videos in the notes loaded so far."}</p>}
    <OlderButton onOlder={onOlder} state={olderState} />
  </>
}

/** Discover with nothing to show, as the iPhone's empty state (FeedView+EmptyStates.swift): why. It asks again on its
 *  own (EMPTY_RETRY_MS), so there is no Refresh. */
function DiscoverEmpty({ text }) {
  return (
    <div class="discover-empty">
      <strong>No Discovery Feed</strong>
      <p>{text}</p>
    </div>
  )
}

/** The tag box, under the header when Hashtag is picked. */
function HashtagBox({ choice, onPick }) {
  const [draft, setDraft] = useState(choice.tag)
  const submit = e => { e.preventDefault(); const tag = normalizeTag(draft); setDraft(tag); onPick({ mode: "hashtag", tag }) }
  return (
    <form class="feed-tag" onSubmit={submit}>
      <input type="search" value={draft} onInput={e => setDraft(e.currentTarget.value)} placeholder="#bitcoin" aria-label="Hashtag"
        enterkeyhint="go" autocapitalize="off" autocorrect="off" spellcheck={false} />
      <button type="submit" class="small">Show</button>
    </form>
  )
}
