// The Vault tab (iPhone VaultTabView): a mode pill on the left (Vault · Notes · Articles · Highlights · Media ·
// Likes · Zaps · Followers, then Messages and the Vault Dashboard: VaultPagesMenu.jsx), and on the right one pill with
// the mode's filters as bare icons and search (VaultToolbar trailingPill). Messages has no envelope there any more
// (Logen, 2026-11-03): it is a page of its own in the menu. A floating "Vault" capsule, coloured by the app's relay
// connections, opens the Vault Dashboard sheet (VaultView+Layout; components/VaultButton.jsx, VaultDashboard.jsx).
// Your own events come from Haven's outbox; what others sent you from Haven's inbox and the relays.
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName, NoteCard } from "../components/NoteCard.jsx"
import { ArticleCard } from "../components/ArticleCard.jsx"
import { Mention, NoteText, TapImage } from "../components/NoteText.jsx"
import { parseRef } from "../net/quotes.js"
import { MediaImage } from "../components/MediaImage.jsx"
import { GridPhoto, GridVideo } from "../components/MediaGrid.jsx"
import { withThumbs } from "../components/grid-thumb.js"
import { imageItem } from "../net/note-media.js"
import { fipsRef } from "../net/fips-ref.js"
import { ago } from "../components/time.js"
import { useBlocks } from "../components/useBlocks.js"
import { useTrustedWeb } from "../components/useDmTrust.js"
import { readSince, unreadFrom, getVaultUnread } from "../net/notify-watch.js"
import { onRound, addRoundWork } from "../net/notify-live.js"
import { lineFocus, openHref, LINE_WAIT_MS } from "../net/notify-show.js"
import { Faces, Who as Names } from "../components/ActivityFaces.jsx"
import { fetchProfiles } from "../net/profiles.js"
import { formatSats, fetchNotes, reactionEmojiSummary } from "../net/notifications.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { receiptTrust } from "../net/zaps.js"
import { VaultSearch } from "./VaultSearch.jsx"
import { BlossomGallery } from "./BlossomGallery.jsx"
import { newestByMode, readSeen, writeSeen, markSeen, baseline, newModes } from "../net/vault-new.js"
import {
  MODES, FILTERS, CLEARABLE, ALL_TITLE, isMode, defaultFilter, nextFilter, validFilter, previewOf, cutPreview, highlightSource, followersOf, followersInWeb, followersSeenAt, markFollowersSeen,
  readOwn, readInbound, readOlder, fetchVault, READ_PAGE, keepVault, keptVault, sinceKept,
  readLists, keepLists, mergeLists, itemsFor, peopleOf, clampSince, readGiven, keepGiven, HIGHLIGHT_KIND, fetchGivenZaps, fetchOwnExtras,
} from "../net/vault-lists.js"
import { PagedList, FIRST_ROWS, MORE_ROWS } from "../components/PagedList.jsx"
import { SkeletonGrid, SkeletonList } from "../components/Loading.jsx"
import { SkeletonRows } from "../components/FeedExtras.jsx"
import { AT_TOP_PX, holdSpot, readingSpot } from "../components/feed-stay.js"
import { VaultButton } from "../components/VaultButton.jsx"
import { dashboardHref, openDashboard } from "../net/dashboard-route.js"
import { ICONS, filterIcon, Icon, Chevron, Menu, MenuItem } from "./vault-ui.jsx"
import { VaultPagesMenu, BOOKMARKS_PAGE } from "./VaultPagesMenu.jsx"
import { MediaPane } from "./lazy-screens.js"
import { nappletsOn } from "../napplet/flag.js"
// ActivityRow is the Notifications row (Faces, notif-who, the unread dot), so its layout has to ship with this screen too:
// the sheet used to arrive only with NotificationsScreen's chunk, and Vault activity faces stacked one per row.
import "../styles/notifications.css"
import { ReactionText } from "../components/CustomEmoji.jsx"

const nowSec = () => Math.floor(Date.now() / 1000)
const MEDIA_RECHECK_MS = 5 * 60_000 // and Media asks the media servers again this often
const scroller = el => el?.closest(".desk-list") ?? null
const modeOf = (hash = location.hash) => { const m = /^#\/?vault\/([a-z]+)/.exec(hash)?.[1]; return isMode(m) ? m : null }

/**
 * The Vault tab's data, as the screen draws it (and the desktop Reader's Vault, napplet/reader-vault.js): your own events
 * from Haven's outbox, what others sent from its inbox and the relays, followers from kind 3s, zaps given, each mode's
 * rows and "new" dots, older pages from Haven, kept between visits. `root`: the screen's element (the row being read is
 * held while answers land; null: nothing to hold).
 */
export function useVault(ctx, root) {
  const { vault, account, session } = ctx
  const me = session.pubkey
  const relays = uniq([...account.relays.read, ...account.relays.write, ...DEFAULT_RELAYS])
  // Coming back to the tab finds it as it was left (the phone keeps VaultTabView alive): list, mode, filter, scroll.
  const [k] = useState(() => keptVault(me))
  const link = modeOf()
  // The phone opens on "Vault"; "#/vault/notes" opens a list straight from a link. The tab's dot goes to where the
  // news is, not to the list you left (BottomTabBar opensNewActivity).
  const [mode, setMode] = useState(() => link ?? (getVaultUnread() > 0 ? "activity" : k?.mode ?? "activity"))
  const [filter, setFilter] = useState(() => k && mode === k.mode ? validFilter(mode, k.filter) : defaultFilter(mode))
  const [own, setOwn] = useState(() => k?.own ?? [])
  const [inboundAll, setInbound] = useState(() => k?.inbound ?? [])
  // Kind 3 lists naming the user, cut down (vault-lists.js compactLists) and kept in this browser between visits.
  const [lists, setLists] = useState(() => k?.lists ?? readLists(me))
  const [givenAll, setGiven] = useState(() => k?.given ?? readGiven(me)) // zap receipts the user paid, kept here (V-W2)
  // Zap receipts their payee's zap service didn't publish (forged), by id. Checked after the first draw, since
  // resolving a zap service takes the network; until then a receipt still needs a valid signed zap request.
  const [forged, setForged] = useState(() => k?.forged ?? new Set())
  const trust = receiptTrust(ctx)
  const screen = async evs => {
    const kept = new Set((await trust(evs).catch(() => evs)).map(e => e.id))
    const out = evs.filter(e => !kept.has(e.id)).map(e => e.id)
    if (out.length) setForged(f => new Set([...f, ...out]))
  }
  const inbound = useMemo(() => forged.size ? inboundAll.filter(e => !forged.has(e.id)) : inboundAll, [inboundAll, forged])
  const given = useMemo(() => forged.size ? givenAll.filter(e => !forged.has(e.id)) : givenAll, [givenAll, forged])
  // New answers go in on their own, as in other Nostr clients (no pill, no Refresh, Logen 2026-11-04). Below the top
  // the row being read keeps its height (components/feed-stay.js). The list looks again after each round of the
  // notify watch (notify-live.js onRound), and when the page comes back to the front or online.
  const [notes, setNotes] = useState(() => k?.notes ?? new Map())
  const [status, setStatus] = useState("")
  const [loaded, setLoaded] = useState(!!k)
  const { blocked } = useBlocks(ctx)
  const network = useTrustedWeb(ctx) // who counts as inside the network: notes from outside it stay out of the Vault list
  // Lines newer than the last look show a dot (VaultActivityList unreadSince): the Vault list's mark as this visit
  // found it, else when this browser started watching the account (notify-watch.js readSince).
  const unreadSince = useRef(unreadFrom(readSeen(me)?.activity ?? 0, readSince(me)))
  const [searching, setSearching] = useState(false)
  const [refreshes, setRefreshes] = useState(0) // bumped to have Media ask the media servers again (BlossomGallery)
  // Rows drawn so far, and whether Haven may hold older own or inbox events than those read (the phone's loadMore).
  const [shown, setShown] = useState(() => k && !link ? k.shown : FIRST_ROWS)
  const [older, setOlder] = useState(() => k?.older ?? { own: false, inbound: false })
  const [paging, setPaging] = useState(false)

  useEffect(() => { const f = () => { const m = modeOf(); if (m) pick(m) }; addEventListener("hashchange", f); return () => removeEventListener("hashchange", f) }, [])

  // A network answer goes in now. Scrolled below the top, the row being read is held at its height as it draws.
  const stay = useRef(null)
  const arrive = (kind, fresh) => {
    if (!fresh?.length) return
    const el = scroller(root.current)
    if (!stay.current && (el ? el.scrollTop : scrollY) >= AT_TOP_PX) stay.current = readingSpot(root.current, el, { attr: "data-row-id" })
    if (kind === "inbound") setInbound(prev => merge(prev, fresh)); else setLists(prev => mergeLists(prev, fresh, me))
  }
  useLayoutEffect(() => {
    const spot = stay.current
    stay.current = null
    if (spot) holdSpot(root.current, scroller(root.current), spot)
  }, [inboundAll, lists])
  // What this browser holds of each marked ask (vault-lists.js relayMarks), read by load: until then, a kept tab's.
  const held = useRef({ inbound: true, own: true, given: readGiven(me).length > 0 })
  const load = async () => {
    const [o, i] = await Promise.all([readOwn(vault, me).catch(() => []), readInbound(vault, me)])
    setOwn(o); setInbound(i); setLoaded(true); setShown(FIRST_ROWS)
    setOlder({ own: o.length >= READ_PAGE, inbound: i.length >= READ_PAGE })
    screen(i) // receipts kept before this check existed
    const settled = () => { setFetched(true); setListsFetched(true); setGivenFetched(true); setOwnFetched(true) }
    if (!navigator.onLine) { setStatus("Offline: showing what this browser's relay holds"); settled(); return }
    setStatus("Checking your relays…")
    // Each relay is asked only for what came after its last full answer (relayMarks), when what that answer brought
    // is held here: Haven's inbox and outbox, the zaps given this browser keeps. Else its newest page again (V-W2).
    held.current = { inbound: i.length > 0, own: o.some(e => e.kind === 7 || e.kind === HIGHLIGHT_KIND), given: readGiven(me).length > 0 }
    // Each answer draws as it lands: the list never waits on the slowest (zaps given, net/vault-lists.js fetchVault).
    const err = await fetchVault(vault, me, relays, { trust, held: held.current, on: {
      inbound: fresh => { arrive("inbound", fresh); setFetched(true) },
      lists: l => { arrive("lists", l); setListsFetched(true) },
      given: g => { setGiven(prev => merge(prev, g)); setGivenFetched(true) },
      own: async () => { const fresh = await readOwn(vault, me).catch(() => []); setOwn(prev => merge(prev, fresh)); setOwnFetched(true) },
      // Enough relays answered, maybe with nothing: an empty mode says so now, not after the slowest (a new account).
      settled: kind => kind === "inbound" ? setFetched(true) : kind === "lists" ? setListsFetched(true)
        : kind === "own" && readOwn(vault, me).catch(() => []).then(fresh => { setOwn(prev => merge(prev, fresh)); setOwnFetched(true) }),
    } })
    setStatus(err ? `Couldn't reach your relays (${err?.message ?? err})` : "")
    settled()
  }
  // Back on a kept tab, and every look after: only what's new since the last one, merged in; the rows drawn and the
  // scroll stay.
  const looked = useRef(0)
  const update = async since => {
    looked.current = nowSec()
    const [o, i] = await Promise.all([readOwn(vault, me).catch(() => []), readInbound(vault, me)])
    setOwn(prev => merge(prev, o)); arrive("inbound", i.filter(e => !keep.current.inbound.some(x => x.id === e.id)))
    if (!navigator.onLine) { setStatus("Offline: showing what this browser's relay holds"); return }
    const err = await fetchVault(vault, me, relays, { trust, since, on: {
      inbound: fresh => arrive("inbound", fresh),
      lists: l => arrive("lists", l),
      given: g => setGiven(prev => merge(prev, g)),
      own: async () => { const fresh = await readOwn(vault, me).catch(() => []); setOwn(prev => merge(prev, fresh)) },
    } })
    setStatus(err ? `Couldn't reach your relays (${err?.message ?? err})` : "")
  }
  useEffect(() => {
    looked.current = nowSec()
    if (!k) { load(); return }
    if (!link && k.scrollY) requestAnimationFrame(() => { const el = scroller(root.current); if (el) el.scrollTop = k.scrollY; else scrollTo(0, k.scrollY) })
    update(sinceKept(k))
  }, [me])
  // On screen, the list reads Haven again after each round of the app's one notify poll, or a live arrival (RT-1,
  // V-W3: it had its own poll every minute beside that one), and when the page is back in front. Its own asks (own
  // likes and highlights, zaps given) ride on that round while it is open. Media also asks the media servers again,
  // less often (MEDIA_RECHECK_MS).
  const modeNow = useRef(mode)
  modeNow.current = mode
  useEffect(() => {
    let mediaAt = Date.now()
    const reread = async () => {
      if (document.hidden) return
      looked.current = nowSec()
      const [o, i] = await Promise.all([readOwn(vault, me).catch(() => []), readInbound(vault, me)])
      setOwn(prev => merge(prev, o)); arrive("inbound", i.filter(e => !keep.current.inbound.some(x => x.id === e.id)))
      const have = new Map((keep.current.lists ?? []).map(l => [l.pubkey, l.created_at]))
      arrive("lists", readLists(me).filter(l => !(have.get(l.pubkey) >= l.created_at)))
      if (modeNow.current === "media" && Date.now() - mediaAt >= MEDIA_RECHECK_MS) { mediaAt = Date.now(); setRefreshes(n => n + 1) }
    }
    const offRound = onRound(() => { reread().catch(() => {}) })
    const offWork = addRoundWork(() => navigator.onLine === false ? null : Promise.allSettled([
      fetchGivenZaps(me, relays, { trust, held: held.current.given, on: g => setGiven(prev => merge(prev, g)) }),
      fetchOwnExtras(vault, me, relays, { held: held.current.own }),
    ]))
    const online = () => { update(clampSince(Math.max(0, looked.current - 60))).catch(() => {}) }
    const back = () => { reread().catch(() => {}) }
    addEventListener("online", online); document.addEventListener("visibilitychange", back)
    return () => { offRound(); offWork(); removeEventListener("online", online); document.removeEventListener("visibilitychange", back) }
  }, [me])
  // What the tab keeps when it's left. The scroll (the desktop's list column, else the page) is noted as it moves:
  // by the time the screen unmounts, the next one may already have changed it.
  const scrolled = useRef(k && !link ? k.scrollY : 0)
  useEffect(() => {
    const el = scroller(root.current), on = el ?? window
    const f = () => { scrolled.current = el ? el.scrollTop : scrollY }
    on.addEventListener("scroll", f, { passive: true }); return () => on.removeEventListener("scroll", f)
  }, [])
  // Zaps given are kept between visits: the relays are then asked only for newer ones (relayMarks "given").
  useEffect(() => { if (given.length) keepGiven(me, given) }, [given])
  const keep = useRef()
  keep.current = { me, mode, filter, own, inbound: inboundAll, lists, given: givenAll, forged, notes, shown, older }
  useEffect(() => () => { const { me: who, ...state } = keep.current; keepVault(who, { ...state, scrollY: scrolled.current }) }, [])

  const pick = m => { setMode(m); setFilter(defaultFilter(m)); setShown(FIRST_ROWS) }
  // Tapping the lit filter on a page whose filters can all be off turns it off: All (Logen 2026-11-04).
  const choose = id => { setFilter(nextFilter(mode, filter, id)); setShown(FIRST_ROWS) }
  // The end of the list nears: draw more rows, and once all are drawn read the page before them from Haven.
  const onMore = async atEnd => {
    if (!atEnd) { setShown(n => n + MORE_ROWS); return }
    if (paging || !(older.own || older.inbound)) return
    setPaging(true)
    const r = await readOlder(vault, me, { own, inbound: inboundAll, more: older }).catch(() => null)
    if (r) {
      if (r.own.length) setOwn(prev => merge(prev, r.own))
      if (r.inbound.length) { setInbound(prev => merge(prev, r.inbound)); screen(r.inbound) }
      setOlder(r.more); setShown(n => n + MORE_ROWS)
    } else setOlder({ own: false, inbound: false })
    setPaging(false)
  }
  const followers = useMemo(() => followersOf(lists, me, blocked), [lists, blocked])
  // The ones in your web: only they light the dot (Logen 2026-11-14); the rest wait in Followers' ··· filter.
  const webFollowers = useMemo(() => followersInWeb(followers, me, network), [followers, network])
  // Seeing the Followers list is what makes its "new" ones old, as on the phone.
  useEffect(() => { if (mode === "followers" && webFollowers.length) markFollowersSeen(me, webFollowers[0].at) }, [mode, webFollowers[0]?.at])

  // "New" in the mode menu: what others sent since each mode was last open. The mode on screen counts as looked at.
  const [seen, setSeen] = useState(() => readSeen(me))
  const [fetched, setFetched] = useState(!!k) // the relays were asked: only then is a first look's baseline whole
  const [listsFetched, setListsFetched] = useState(!!k) // Followers' own answer
  const [givenFetched, setGivenFetched] = useState(!!k) // Zaps given's own answer, after every payee is checked
  const [ownFetched, setOwnFetched] = useState(!!k) // your likes and highlights from the relays
  // The next visit draws its Followers and follow lines from these before any relay answers.
  useEffect(() => { if (listsFetched) keepLists(me, lists) }, [lists, listsFetched])
  // Which answer a mode's "nothing here" waits for; until then it shows its skeleton.
  const ready = mode === "followers" ? listsFetched : mode === "zaps" && filter === "given" ? givenFetched
    : (mode === "likes" && filter === "given") || mode === "highlights" ? fetched && ownFetched : fetched
  const newest = newestByMode(inbound, me, blocked)
  useEffect(() => {
    if (!loaded || (!seen && !fetched)) return
    let next = (seen && readSeen(me)) ?? seen ?? baseline(newest) // the stored marks: leaving the Vault list moves them
    if (newest[mode]) next = markSeen(next, mode, newest[mode])
    // The Vault list shows every line, follows and held arrivals included, so a look at it sees all of them up to now
    // (the iPhone's activityVisit marks now): the tab's dot and the title's count clear (useNotifyWatch).
    if (mode === "activity") next = markSeen(next, "activity", nowSec())
    if (JSON.stringify(next) !== JSON.stringify(seen)) { setSeen(next); writeSeen(me, next) }
  }, [loaded, fetched, mode, newest[mode], seen === null])
  // Leaving the Vault list moves its mark to now too, as the iPhone's does: what came in while it was open was seen.
  useEffect(() => {
    if (mode !== "activity") return
    return () => { const s = readSeen(me); if (s) writeSeen(me, markSeen(s, "activity", nowSec())) }
  }, [mode, me])
  const followersSeen = followersSeenAt(me)
  const fresh = loaded && seen ? newModes(newest, seen, { current: mode, followersAt: webFollowers[0]?.at, followersSeen: followersSeen || Infinity }) : new Set()

  // The current list's rows, sorted once per change of what they're built from, not on every render.
  const items = useMemo(() => withThumbs(mode, filter, itemsFor(mode, filter, { own, inbound, given, followers, me, blocked, trusted: network }), own), [mode, filter, own, inbound, given, followers, blocked, network])
  // Likes and Zaps rows name the note they were about.
  const wanted = mode === "likes" || mode === "zaps" ? items.map(r => r.noteId).filter(id => id && !notes.has(id)) : []
  useEffect(() => { if (wanted.length) fetchNotes(vault, wanted, relays).then(found => setNotes(prev => new Map([...prev, ...found]))).catch(() => {}) }, [wanted.join()])
  // Names and faces, asked once for everyone the list names: the rows drawn so far first, then the rest
  // (net/profiles.js reads Haven /feed, then the relays, and keeps what they send).
  const asked = useRef(new Set())
  const people = useMemo(() => peopleOf(mode, items), [mode, items])
  useEffect(() => {
    const onScreen = peopleOf(mode, items.slice(0, shown)).filter(pk => !asked.current.has(pk))
    const rest = people.filter(pk => !asked.current.has(pk) && !onScreen.includes(pk))
    for (const pk of [...onScreen, ...rest]) asked.current.add(pk)
    if (onScreen.length) fetchProfiles(vault, onScreen, relays).catch(() => {})
    if (rest.length) fetchProfiles(vault, rest, relays).catch(() => {})
  }, [people, shown])

  // Anyone can reply, react, zap or follow: only a follow's (or your own) picture host and inline images are fetched.
  const trusted = pk => pk === me || account.follows.includes(pk)
  const filters = FILTERS[mode]
  const f = filters.find(x => x.id === filter) ?? { id: "", title: ALL_TITLE[mode] ?? "All", pill: "All" }
  return { me, mode, filter, filters, f, fresh, pick, choose, searching, setSearching, status, loaded, items, followers, notes, trusted, unreadSince: unreadSince.current, refreshes, ready, shown, onMore, paging, older, reveal: n => setShown(s => Math.max(s, n)) }
}

const LIT_MS = 3000 // how long the landed line stays outlined, as on the phones
/**
 * A notification click's line (net/notify-show.js lineLanding: "#/vault/activity?line=<id>"; Apple #3215, Android
 * #3332): the Vault list scrolls to it and outlines it, and it alone loses its "new" dot; a tap on it opens the note.
 * No such line within LINE_WAIT_MS: where the click went before (its `then`). -> { lit: the outlined line's id or "",
 * landed: Set of ids landed on this visit }
 */
function useLineFocus(root, { mode, items, loaded, shown, pick, reveal, setSearching }) {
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
    const el = [...(root.current?.querySelectorAll("[data-row-id]") ?? [])].find(e => e.dataset.rowId === want.line)
    if (!el) return
    el.scrollIntoView({ block: "center" })
    landed.current.add(want.line); setLit(want.line); setWant(null)
  }, [want, items, loaded, mode, shown])
  useEffect(() => { if (!lit) return; const t = setTimeout(() => setLit(""), LIT_MS); return () => clearTimeout(t) }, [lit])
  return { lit, landed: landed.current }
}

/** `desk`: the desktop's list column, where the modes are a segmented header and Messages is a sidebar row. */
export function VaultScreen({ ctx, desk = false }) {
  const root = useRef()
  const { me, mode, filter, filters, f, fresh, pick, choose, searching, setSearching, status, loaded, items, followers, notes, trusted, unreadSince, refreshes, ready, shown, onMore, paging, older, reveal } = useVault(ctx, root)
  const focus = useLineFocus(root, { mode, items, loaded, shown, pick, reveal, setSearching })
  return (
    <main class="screen vault" ref={root}>
      <header class="screen-head vault-head">
        {desk ? (
          <div class="vault-modes" role="tablist" aria-label="Vault">
            {MODES.map(x => <button key={x.id} role="tab" aria-selected={x.id === mode} class={x.id === mode ? "on" : ""} title={fresh.has(x.id) ? `${x.title}: new` : x.title} onClick={() => (nappletsOn() ? (location.hash = `#/vault/${x.id}`) : pick(x.id))}><Icon d={ICONS[x.id]} /><span>{x.title}</span>{fresh.has(x.id) && <span class="vault-new-dot" aria-label="new" />}</button>)}
            {/* Bookmarks (kind 10003, BookmarksScreen.jsx): a page of its own, as in the phone's Vault menu. */}
            <button role="tab" aria-selected={false} title={BOOKMARKS_PAGE.title} onClick={() => (location.hash = BOOKMARKS_PAGE.href)}><Icon d={ICONS.bookmarks} /><span>{BOOKMARKS_PAGE.title}</span></button>
          </div>
        ) : (
          <VaultPagesMenu ctx={ctx} current={mode} fresh={fresh} onPick={pick} />
        )}
        {!desk ? (
          <div class="vault-capsule">
            {filters.length > 0 && <>
              <CapsuleFilters mode={mode} filters={filters} filter={filter} current={f} onChoose={choose} />
              <span class="vault-capsule-line" aria-hidden="true" />
            </>}
            <button class={`vault-capsule-btn ${searching ? "on" : ""}`} onClick={() => setSearching(!searching)} aria-label="Search your vault" aria-pressed={searching} title="Search your vault"><Icon d={ICONS.search} size={18} /></button>
          </div>
        ) : (
        <div class="vault-right">
          <a class="vault-pill-btn" href={dashboardHref()} onClick={e => { e.preventDefault(); openDashboard() }} aria-label="Vault Dashboard" title="Vault Dashboard"><Icon d={ICONS.dashboard} /></a>
          {filters.length > 0 && (
            <Menu label={<><Icon d={ICONS.filter} /><span>{f?.pill ?? f?.title}</span><Chevron /></>} title={`Filter: ${f?.title}`} align="right">
              {filters.map(x => <MenuItem key={x.id} on={x.id === filter} onClick={() => choose(x.id)}>{x.title}</MenuItem>)}
              {CLEARABLE.has(mode) && filter && <MenuItem on={false} onClick={() => choose(filter)}>Show {f.id ? ALL_TITLE[mode].toLowerCase() : "all"}</MenuItem>}
            </Menu>
          )}
          <button class="vault-pill-btn" onClick={() => setSearching(!searching)} aria-label="Search your vault" aria-pressed={searching} title="Search your vault"><Icon d={ICONS.search} /></button>
        </div>
        )}
      </header>
      {searching ? <VaultSearch ctx={ctx} onClose={() => setSearching(false)} /> : <>
      <div class="status-line keep">{status}</div>
      {!loaded ? <VaultSkeleton mode={mode} /> : <List ctx={ctx} mode={mode} filter={filter} items={items} me={me} followers={followers} notes={notes} trusted={trusted} unreadSince={unreadSince} refreshes={refreshes} fetched={ready} focus={focus} page={{ shown, onMore, busy: paging, older: older.own || older.inbound }} onFollowers={() => pick("followers")} />}
      </>}
      <VaultButton desk={desk} />
    </main>
  )
}


/**
 * The phone capsule's filters (Logen 2026-11-04): at most two up front as bare icons, lit when on, a tap on the lit one
 * turning it off where the page allows (vault-lists.js CLEARABLE); Media's types as one menu; extras (Outside your
 * web, In your notes) in the page's ··· menu.
 */
function CapsuleFilters({ mode, filters, filter, current, onChoose }) {
  const up = filters.filter(x => !x.more && !x.group)
  const types = filters.filter(x => x.group === "type")
  const more = filters.filter(x => x.more)
  const typeOn = types.find(x => x.id === filter)
  const moreOn = more.find(x => x.id === filter)
  return (
    <div class="vault-capsule-filters" role="group" aria-label={`Filter: ${current.title}`}>
      {types.length > 0 && (
        <Menu label={<Icon d={typeOn ? filterIcon(mode, typeOn.id) : ICONS.grid} size={18} />} title={`Type: ${typeOn?.title ?? "All media"}`} align="right" pill={`vault-capsule-btn${typeOn ? " on" : ""}`}>
          {types.map(x => <MenuItem key={x.id} on={x.id === filter} onClick={() => onChoose(x.id)}>{x.title}</MenuItem>)}
        </Menu>
      )}
      {up.map(x => <button key={x.id} class={`vault-capsule-btn ${x.id === filter ? "on" : ""}`} aria-pressed={x.id === filter} aria-label={x.title} title={x.title} onClick={() => onChoose(x.id)}><Icon d={filterIcon(mode, x.id)} size={18} /></button>)}
      {more.length > 0 && (
        <Menu label={<Icon d={ICONS.more} size={18} width={3.4} />} title={moreOn ? `More filters: ${moreOn.title}` : "More filters"} align="right" pill={`vault-capsule-btn${moreOn ? " on" : ""}`}>
          {more.map(x => <MenuItem key={x.id} on={x.id === filter} onClick={() => onChoose(x.id)}>{x.title}</MenuItem>)}
        </Menu>
      )}
    </div>
  )
}

/** The list's shape while the relay is read: tiles for media, people rows for followers, cards otherwise. */
function VaultSkeleton({ mode }) {
  if (mode === "media") return <SkeletonGrid count={12} gridClass="vault-grid" tileClass="vault-thumb" label="Loading your media…" />
  if (mode === "followers") return <SkeletonList rowClass="person-row" label="Loading your followers…" />
  if (mode === "notes" || mode === "articles" || mode === "highlights") return <SkeletonRows count={4} label="Loading your vault…" />
  return <SkeletonList rowClass="note notification" avatar={32} label="Loading your vault…" />
}

function merge(prev, fresh) {
  const by = new Map(prev.map(e => [e.id, e]))
  for (const e of fresh) by.set(e.id, e)
  return [...by.values()]
}


const Grid = ({ children }) => <div class="vault-grid">{children}</div>

export function List({ ctx, mode, filter, items, me, followers, notes, trusted, unreadSince = Infinity, refreshes = 0, fetched = true, focus = { lit: "", landed: new Set() }, page = { shown: Infinity, onMore: () => {} }, onFollowers }) {
  // Nothing in this browser's relay yet, but the relays are still being asked: placeholders, not "nothing here".
  const Empty = ({ text }) => fetched ? <p class="empty">{text}</p> : <VaultSkeleton mode={mode} />
  // A call, not a component made here: a new component type each render would draw every row again.
  // A list that is empty so far but may have older rows in Haven still pages, so its end marker can ask for them.
  const paged = (items, render, wrap) => <PagedList items={items} render={render} wrap={wrap} shown={page.shown} onMore={page.onMore} busy={page.busy} />
  switch (mode) {
    case "activity": {
      const rows = items
      return (rows.length || page.older) ? paged(rows, r => <ActivityRow key={r.id} row={r} trusted={trusted} unread={r.created_at > unreadSince && !focus.landed.has(r.id)} lit={r.id === focus.lit} onFollowers={onFollowers} />) : <Empty text={filter === "outside" ? "Nothing from outside your web tags you. Replies and mentions from people outside it would land here." : filter === "mentions" ? "No replies, mentions or quotes yet." : "Nothing has come in yet. Replies, likes, zaps, reposts and new followers land here."} />
    }
    case "notes": {
      const list = items
      return (list.length || page.older) ? paged(list, n => <NoteCard key={n.id} event={n} trusted={trusted} />) : <Empty text={filter === "tagged" ? "No notes tag you yet." : "No notes yet."} />
    }
    case "articles": {
      const list = items
      return (list.length || page.older) ? paged(list, a => <ArticleCard key={a.id} event={a} />) : <Empty text={filter === "recipes" ? "No recipes found. Recipes are articles tagged zapcooking or nostrcooking." : "Long-form posts you write or are tagged in land here."} />
    }
    case "highlights": {
      const list = items
      return (list.length || page.older) ? paged(list, h => <HighlightCard key={h.id} event={h} trusted={trusted} />) : <Empty text="No highlights yet." />
    }
    case "media": {
      // The napplet switch on: the Media napplet (plan P5); "In your notes" stays here either way.
      if (filter !== "notes") return nappletsOn() ? <MediaPane ctx={ctx} filter={filter} /> : <BlossomGallery ctx={ctx} filter={filter} refreshes={refreshes} />
      // `p.thumb`: the note's imeta thumb when it names one (withThumbs), else the original; a video, its poster.
      const list = items
      return (list.length || page.older)
        ? paged(list, p => <a key={p.url} href={`#/thread/${p.noteId}`} class="vault-thumb">{p.item?.type === "video" ? <GridVideo poster={p.poster} /> : <GridPhoto item={p.item} thumb={p.thumb} author={me} />}</a>, Grid)
        : <Empty text="Pictures from your notes show here." />
    }
    case "likes": return (items.length || page.older) ? paged(items, r => <EngagementRow key={r.id} row={r} note={notes.get(r.noteId)} me={me} trusted={trusted} />) : <Empty text={filter === "given" ? "You haven't liked anything from here yet." : "No likes on your notes yet."} />
    case "zaps": return (items.length || page.older) ? paged(items, r => <EngagementRow key={r.id} row={r} note={notes.get(r.noteId)} me={me} trusted={trusted} />) : <Empty text={filter === "given" ? "No zaps you paid were found on your relays." : "No zaps on your notes yet."} />
    case "followers": {
      const list = items
      return list.length
        ? <><div class="section-label">{list.length} follower{list.length === 1 ? "" : "s"} {filter === "outside" ? "outside" : "in"} your web</div>{paged(list, f => <a key={f.pubkey} class="person-row" data-row-id={f.pubkey} href={`#/profile/${f.pubkey}`}><Avatar pubkey={f.pubkey} size={40} load={trusted(f.pubkey)} /><span class="person-names"><AuthorName pubkey={f.pubkey} /><span class="person-sub">followed you {ago(f.at)} ago</span></span></a>)}</>
        : <Empty text={filter === "outside" ? "No followers from outside your web." : followers.length ? "No followers in your web yet. The ··· menu lists the ones outside it." : "No followers found on your relays yet."} />
    }
    default: return null
  }
}


const LANDED = "outline: 2px solid rgb(var(--accent-rgb)); outline-offset: -2px" // the line a notification click landed on
/** One "Vault" line: who did what, the text or the note it was about, the pictures as thumbnails (your own notes').
 *  `trusted(pubkey)`: whose avatar and inline images may load; a stranger's would tell their server your IP.
 *  A tap opens what it's about (VaultActivityList.openActivity): the note, else the Followers list when several
 *  followed you that day (`onFollowers`), else the person. */
export function ActivityRow({ row, trusted = () => false, unread = false, lit = false, onFollowers }) {
  const ok = trusted(row.actors[0])
  const open = row.openId ? () => { location.hash = `#/thread/${row.openId}` }
    : row.kind === "follow" && row.actors.length > 1 && onFollowers ? onFollowers
    : row.actors[0] ? () => { location.hash = `#/profile/${row.actors[0]}` } : undefined
  return (
    <article class={`note notification${unread ? " unread" : ""}${open ? " tappable" : ""}${lit ? " landed" : ""}`} style={lit ? LANDED : undefined} data-row-id={row.id} onClick={open && (e => { if (!e.target.closest("a, button")) open() })}>
      <div class="note-head">
        <Faces who={row.actors} trusted={trusted} />
        <time class="note-time" datetime={new Date(row.created_at * 1000).toISOString()}>{ago(row.created_at)}</time>
        {unread && <span class="notif-dot" role="img" aria-label="New" title="New" />}
      </div>
      <div class="notif-who"><Names who={row.actors} /> <ReactionText text={verb(row)} load={ok} /></div>
      {["reply", "mention", "quote", "article", "highlight"].includes(row.kind)
        ? <NoteText content={row.preview} images={ok} />
        : row.preview ? <div class="repost-line vault-about"><span><PreviewText text={cut(row.preview)} /></span></div> : null}
      {row.images.length > 0 && <div class="vault-thumbs">{row.images.slice(0, 4).map(u => <ActivityThumb key={u} url={u} by={row.imagesBy} load={trusted(row.imagesBy)} />)}</div>}
    </article>
  )
}

/** A row's picture. Yours or a follow's loads; a stranger's https picture waits for a tap (NoteText TapImage), or
 *  drawing the row would tell their server your IP and when you read it. A .fips link goes to MediaImage, whose own
 *  gate (meshAllowed) already holds a stranger's back. */
export function ActivityThumb({ url, by, load = false }) {
  if (load || fipsRef(url)) return <MediaImage item={imageItem(url)} author={by} loading="lazy" />
  return <TapImage src={url} />
}

/** What they did, in the phone's words (VaultActivityList verb). */
export function verb(row) {
  switch (row.kind) {
    case "reply": return "replied to you"
    case "mention": return "mentioned you"
    case "quote": return "quoted your note"
    case "repost": return "reposted your note"
    case "like": { const e = reactionEmojiSummary(row.emojis); return e === "❤️" ? "liked your note" : `reacted ${e} to your note` }
    case "zap": return row.openId ? `zapped your note ${row.sats.toLocaleString()} sats` : `zapped you ${row.sats.toLocaleString()} sats`
    case "follow": return "followed you"
    case "article": return "tagged you in an article"
    case "highlight": return "highlighted you"
    default: return ""
  }
}

/** A Likes or Zaps row: who, what, and the note it was about. */
function EngagementRow({ row, note, me, trusted = () => false }) {
  const mine = row.who[0] === me
  const open = row.noteId ? () => { location.hash = `#/thread/${row.noteId}` } : undefined
  return (
    <article class={`note notification ${open ? "tappable" : ""}`} data-row-id={row.id} onClick={open && (e => { if (!e.target.closest("a, button")) open() })}>
      <div class="note-head">
        <Avatar pubkey={row.who[0]} size={32} load={trusted(row.who[0])} />
        <span class="notif-who">{mine ? "You" : <Who who={row.who} />} {row.type === "reaction" ? `liked ${row.emoji !== "❤️" ? row.emoji : ""}`.trim() : "⚡ zapped"}{mine && row.to && <> <AuthorName pubkey={row.to} /></>}{row.type === "zap" && row.sats ? ` ${formatSats(row.sats)} sats` : ""}</span>
        <time class="note-time" datetime={new Date(row.created_at * 1000).toISOString()}>{ago(row.created_at)}</time>
      </div>
      {row.noteId && <About note={note} />}
    </article>
  )
}

function Who({ who }) {
  const [a, b, ...rest] = who
  if (!b) return <AuthorName pubkey={a} />
  if (!rest.length) return <><AuthorName pubkey={a} /> and <AuthorName pubkey={b} /></>
  return <><AuthorName pubkey={a} />, <AuthorName pubkey={b} /> and {rest.length} other{rest.length > 1 ? "s" : ""}</>
}

function About({ note }) {
  if (!note) return <div class="repost-line vault-about muted">a note</div>
  const text = previewOf(note)
  return <div class="repost-line vault-about"><span style="flex: none"><AuthorName pubkey={note.pubkey} />:</span><span>{text ? <PreviewText text={cut(text)} /> : "(media)"}</span></div>
}

const cut = s => cutPreview(s)

/** A preview line with its nostr:npub / nprofile people as @names linking to their profile (NoteText's Mention: the
 *  short npub until the name loads); the rest stays plain text. */
function PreviewText({ text }) {
  return String(text).split(/(nostr:[a-z0-9]+)/i).map((s, i) => {
    if (i % 2 === 0) return s
    const q = parseRef(s.slice(6))
    return q?.type === "profile" ? <Mention key={i} pubkey={q.pubkey} /> : s
  })
}

/** A NIP-84 highlight: the quoted text and where it came from. */
function HighlightCard({ event, trusted = () => false }) {
  const src = highlightSource(event)
  return (
    <article class="note highlight">
      <div class="note-head"><Avatar pubkey={event.pubkey} size={32} load={trusted(event.pubkey)} /><AuthorName pubkey={event.pubkey} /><time class="note-time">{ago(event.created_at)}</time></div>
      <blockquote class="vault-quote">{event.content}</blockquote>
      {src && <div class="person-sub">{/^https?:/.test(src) ? <a href={src} target="_blank" rel="noopener">{src}</a> : /^[0-9a-f]{64}$/.test(src) ? <a href={`#/thread/${src}`}>from a note</a> : src}</div>}
    </article>
  )
}
