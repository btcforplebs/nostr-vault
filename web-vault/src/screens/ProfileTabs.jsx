// The tab bar and list under a profile header (net/profile-tabs.js), shared by your profile and someone else's.
// `notes` is the profile's own stream (kind 1s and 6s) and `tagged` the notes that tag it, each from useNoteStream;
// `articles` its kind 30023s, null while they load (the Articles tab shows only once there are some). `pubkey` keeps
// their own notes out of Tagged, `blocked` keeps out people the user blocked. `shop` is their listings (net/profile-tabs.js
// fetchShop), null while they load; `own` keeps the Shop tab up on your own profile with nothing listed. `songs` and
// `lists` are their songs and 34139s (readers/nostr-playlists.js personMusic), for the Music tab.
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { NoteCardMemo } from "../components/NoteCard.jsx"
import { ArticleCard } from "../components/ArticleCard.jsx"
import { MediaGrid } from "../components/MediaGrid.jsx"
import { OlderButton, SkeletonRows } from "../components/FeedExtras.jsx"
import { SkeletonGrid } from "../components/Loading.jsx"
import { profileShelf } from "../readers/nostr-playlists.js"
import { ProfileMusic } from "./ProfileMusic.jsx"
import { songItem, visibleSongs } from "../readers/nostr-music.js"
import { AUTO_PAGES, QUIET_PAGES, emptyText, isNoteTab, latestArticles, mergeOlder, shopEmptyText, splitProfileNotes, taggedNotes, visibleTabs } from "../net/profile-tabs.js"
import { ListingView, MarketTile } from "../readers/MarketplaceScreen.jsx"
import { ProfileTabRow, TabIcon } from "./ProfileTabRow.jsx"

if (import.meta.env) import("../styles/feeds.css")

/** The opening list draws at most this often while relays answer. */
export const DRAW_MS = 150
/** A page asked for by scrolling waits this long after one a relay was quiet on; Try again doesn't. */
export const QUIET_WAIT_MS = 5000

/**
 * One of a profile's note streams, paged back as the iPhone's ProfileFeedLoader pages: `open(show)` loads the opening
 * list (show() puts up a first, cached one meanwhile); `older(until)` goes a page further back. Both answer with
 * pageState (net/person-pages.js): the whole list down to where a note could be missing, whether there is `more`, and
 * whether nobody answered (`silent`: it stops there until Try again). A plain list is a page at or before `until`, the
 * last note, and two quiet ones in a row end it. `deps` start it again. `prepend(evs)` puts live notes on top.
 * `loadOlder(e)`: with an event it was asked for by hand. `paused`: pages in a row brought nothing, so it goes on by
 * hand. -> { items, opening, paging, hasMore, silent, paused, loadOlder, reload, prepend }
 */
export function useNoteStream(open, older, deps) {
  const [items, setItems] = useState([])
  const [opening, setOpening] = useState(true)
  const [paging, setPaging] = useState(false)
  const [end, setEnd] = useState({ more: true, silent: false, paused: false })
  const s = useRef({ gen: 0, quiet: 0, items: [], live: [], paging: false, opening: true, more: true, silent: false, wait: false, endedAt: 0 }).current
  const fns = useRef({})
  fns.current = { open, older }
  const ends = ({ more, silent = false, wait = false }) => {
    Object.assign(s, { more, silent, wait, endedAt: Date.now() })
    setEnd({ more, silent, paused: s.quiet >= AUTO_PAGES })
  }
  // Notes that came live are on the list whatever the page says: one that couldn't be saved is only here.
  const put = list => { s.items = s.live.length ? mergeOlder(list, s.live).list : list; setItems(s.items) }
  const reload = async () => {
    const gen = ++s.gen
    s.quiet = 0; s.opening = true; s.live = []
    setOpening(true); ends({ more: true })
    clearTimeout(s.drawAt); s.drawAt = null
    // The opening's in-between lists (one per relay answer) draw at most every DRAW_MS, the first at once and the last
    // as soon as the opening ends: each draw redrew the list, 9-12 times per open (profile perf review 11-27, #4).
    let drawn = false
    const draw = () => { s.drawAt = null; if (gen === s.gen) setItems(s.items) }
    const show = evs => {
      if (gen !== s.gen) return
      s.items = evs
      if (!drawn) { drawn = true; setItems(evs) } else s.drawAt ??= setTimeout(draw, DRAW_MS)
    }
    try {
      const r = await fns.current.open(show)
      if (gen !== s.gen) return
      clearTimeout(s.drawAt); s.drawAt = null
      put(Array.isArray(r) ? r : r.list)
      ends(Array.isArray(r) ? { more: r.length > 0 } : r)
    } catch { if (gen === s.gen) ends({ more: true, silent: true }) } finally { if (gen === s.gen) { s.opening = false; setOpening(false) } }
  }
  useEffect(() => { reload(); return () => { s.gen++; clearTimeout(s.drawAt); s.drawAt = null } }, deps)
  // Notes that arrived live (profile-live.js): on top of the list, once each, newest first, without reading it again.
  const prepend = evs => {
    // One dated below the list's end waits there with the rest.
    const low = s.more ? s.items.at(-1)?.created_at : undefined
    const { list, grew } = mergeOlder(s.items, low == null ? evs : evs.filter(e => e.created_at >= low)) // merges and sorts newest first
    if (!grew) return
    s.live = [...s.live, ...evs.filter(e => low == null || e.created_at >= low)]
    s.items = list; setItems(list)
  }
  const loadOlder = async e => {
    const byHand = !!e
    // Not while the opening load runs: its list replaces what a page would add.
    if (s.opening || s.paging || !s.more || (s.silent && !byHand)) return
    const gen = s.gen
    s.paging = true; setPaging(true)
    if (byHand) s.quiet = 0
    try {
      const wait = !byHand && s.wait ? s.endedAt + QUIET_WAIT_MS - Date.now() : 0
      if (wait > 0) await new Promise(r => setTimeout(r, wait))
      if (gen !== s.gen) return
      const had = s.items.length
      const r = await fns.current.older(s.items.at(-1)?.created_at).catch(() => ({ list: s.items, more: true, silent: true }))
      if (gen !== s.gen) return
      put(Array.isArray(r) ? mergeOlder(s.items, r).list : r.list)
      s.quiet = s.items.length > had ? 0 : s.quiet + 1
      ends(Array.isArray(r) ? { more: s.quiet < QUIET_PAGES } : r)
    } finally { s.paging = false; setPaging(false) }
  }
  return { items, opening, paging, hasMore: end.more, silent: end.silent, paused: end.paused, loadOlder, reload, prepend }
}

/** Nobody answered the last page (the phones' words). */
const NO_ANSWER = "No relay answered, so more posts can't load."

export function ProfileTabs({ notes, tagged, articles, shop, songs = null, lists = null, own = false, pubkey, blocked, inside }) {
  const [tab, setTab] = useState("notes")
  const [listing, setListing] = useState(null)
  const split = useMemo(() => splitProfileNotes(notes.items), [notes.items])
  const tags = useMemo(() => taggedNotes(tagged.items, pubkey, blocked, inside), [tagged.items, pubkey, blocked, inside])
  const arts = useMemo(() => (articles ? latestArticles(articles) : []), [articles])
  const listings = shop ?? []
  // Their songs on Nostr (Audio plan B3), minus blocks and mutes; a tab only once there are some.
  const shown = useMemo(() => visibleSongs(songs ?? [], blocked), [songs, blocked])
  const tunes = useMemo(() => shown.map(s => songItem(s)), [shown])
  // Their albums or playlists (kind 34139), above the songs.
  const shelf = useMemo(() => profileShelf(lists, shown, pubkey), [lists, shown, pubkey])
  const tabs = visibleTabs(arts, listings, own, tunes)
  const on = tabs.some(t => t.id === tab) ? tab : "notes"
  const stream = on === "tagged" ? tagged : notes
  const list = on === "shop" ? listings : on === "music" ? tunes : on === "articles" ? arts : on === "tagged" ? tags : split[on]
  const olderLeft = stream.hasMore
  const loading = (stream.opening && !list.length) || stream.paging
  const tabCount = id => ({
    n: id === "shop" ? listings.length : id === "music" ? tunes.length : id === "articles" ? arts.length : id === "tagged" ? tags.length : split[id]?.length ?? 0,
    more: isNoteTab(id) && (id === "tagged" ? tagged : notes).hasMore,
  })

  // An empty tab pages back by itself, up to AUTO_PAGES, then offers "Look further back" (autoPageEmptyTab).
  const spent = useRef({})
  useEffect(() => {
    if (!isNoteTab(on) || list.length || stream.opening || stream.paging || !olderLeft || stream.silent) return
    const n = spent.current[on] ?? 0
    if (n >= AUTO_PAGES) return
    spent.current[on] = n + 1
    stream.loadOlder()
  }, [on, list.length, stream.opening, stream.paging, olderLeft, stream.silent])

  // A listing opens in place of the tabs, as the Marketplace's does; Back returns to the Shop.
  if (listing) return <ListingView listing={listing} onBack={() => setListing(null)} />
  return (
    <>
      <ProfileTabRow tabs={tabs} on={on} onPick={setTab} count={tabCount} />
      {on === "shop" ? (!list.length
        ? <div class="empty" style="padding-block:36px"><span style="opacity:.5"><TabIcon id="shop" size={24} /></span><p style="margin:10px 0 0">{shopEmptyText({ loading: shop === null, own })}</p></div>
        : <div class="market-grid">{list.map(l => <MarketTile key={l.id} listing={l} onOpen={() => setListing(l)} />)}</div>)
        : !list.length && loading ? (on === "media" ? <SkeletonGrid count={9} tileClass="media-tile" /> : <SkeletonRows count={3} label={emptyText(on, { loading })} />)
        : !list.length ? (
        <>
          <p class="empty">{isNoteTab(on) && stream.silent ? NO_ANSWER : emptyText(on, { loading, olderLeft })}</p>
          {isNoteTab(on) && olderLeft && <button type="button" class="more" onClick={stream.loadOlder}>{stream.silent ? "Try again" : "Look further back"}</button>}
        </>
      ) : on === "media" ? <MediaGrid tiles={list} />
        : on === "music" ? <ProfileMusic shelf={shelf} tracks={list} />
        : on === "articles" ? list.map(a => <ArticleCard key={a.id} event={a} />)
        : list.map(n => <NoteCardMemo key={n.id} event={n} memoryOnly={on === "tagged"} />)}
      {list.length > 0 && isNoteTab(on) && !stream.opening && (stream.silent && !stream.paging
        ? <><p class="feed-end muted" role="status">{NO_ANSWER}</p><button type="button" class="more" onClick={stream.loadOlder}>Try again</button></>
        : stream.paused && olderLeft && !stream.paging ? <button type="button" class="more" onClick={stream.loadOlder}>Look further back</button>
        : <OlderButton onOlder={stream.loadOlder} state={stream.paging ? "busy" : stream.hasMore ? "" : "end"} />)}
    </>
  )
}
