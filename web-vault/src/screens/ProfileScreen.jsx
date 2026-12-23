// The user's profile: the tabs (ProfileTabs.jsx) over their notes, replies and reposts, read from Haven's outbox route
// after a network backfill into it and paged further back the same way, the notes that tag them, and their articles.
// New notes arrive live (net/profile-live.js). It looks again, for what is newer only, when the page comes back to the
// front or online while it is at the top (components/auto-look.js: no Refresh button, Logen 2026-11-04), and when
// Profile is tapped again while on it (MyProfileView's havenProfileScrollToTop).
import { scrollToTop } from "../components/motion.js"
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { feedScroller, scrollTopOf } from "../components/FeedExtras.jsx"
import { useAutoLook } from "../components/auto-look.js"
import { AT_TOP_PX } from "../components/feed-stay.js"
import { ProfileHeader } from "../components/ProfileHeader.jsx"
import { webKeysOf } from "../net/followers.js"
import { OutsideWeb, profileOutside } from "../components/outside-web.js"
import { useBlocks } from "../components/useBlocks.js"
import { useWebTrust } from "../components/useWebTrust.js"
import { ProfileTabs, useNoteStream } from "./ProfileTabs.jsx"
import { WotButton } from "./PersonScreen.jsx"
import { EditProfile } from "./EditProfile.jsx"
import { readOwn, storeAll } from "../net/sync.js"
import { markOwnAsked, ownSince, watchProfile } from "../net/profile-live.js"
import { anyConnected, olderTagged, openOwnNotes, openTagged, ownBook, ownOlder, syncOwnPage, taggedBook } from "../net/person.js"
import { pageState } from "../net/person-pages.js"
import { fetchShop } from "../net/profile-tabs.js"
import { personMusic } from "../readers/nostr-playlists.js"
import { parseHash } from "../desktop/routes.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import "../styles/person.css"
import { ShareProfileButton } from "../components/ShareProfile.jsx"
import { BOX } from "../box/mode.js"

const GEAR = "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"
// Vault Mesh: three filled dots on a triangle joined by dotted lines (Apple point.3.filled.connected.trianglepath.dotted, #3572).
const MeshIcon = () => (
  <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" aria-hidden="true">
    <path d="M10.6 6.9L6 15.3M13.4 6.9L18 15.3M7.4 18.5h9.2" stroke-dasharray="0.1 2.8" stroke-width="2.2" />
    <circle cx="12" cy="4.8" r="2.9" fill="currentColor" stroke="none" />
    <circle cx="4.8" cy="18.4" r="2.9" fill="currentColor" stroke="none" />
    <circle cx="19.2" cy="18.4" r="2.9" fill="currentColor" stroke="none" />
  </svg>
)
const PERSON = "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21a8 8 0 0 1 16 0"
const Icon = ({ d, fill }) => <svg viewBox="0 0 24 24" width="18" height="18" fill={fill ? "currentColor" : "none"} stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={d} /></svg>
// The opening load; older pages go PERSON_PAGE at a time.
const OPENING = 300

export function ProfileScreen({ ctx }) {
  const { vault, account, session } = ctx
  const me = session.pubkey
  const [articles, setArticles] = useState(null)
  const [shop, setShop] = useState(null)
  const [songs, setSongs] = useState(null)
  const [playlists, setPlaylists] = useState(null)
  const [round, setRound] = useState(0) // bumped by a refresh: the streams and articles load again
  const [editing, setEditing] = useState(false)
  const { blocked } = useBlocks(ctx)
  const web = useWebTrust(ctx)
  // Following, Followers and whoever the page brings in count or show only inside your web (outside-web.js).
  const webKeys = useMemo(() => webKeysOf(web.gate), [web.gate])
  const outside = useMemo(() => profileOutside(web.inside, me), [web.gate, me])
  // Opened before your relay list is in, only the defaults are known: the lists load again when it changes.
  const writeRelays = uniq([...account.relays.write, ...DEFAULT_RELAYS]), readRelays = uniq([...account.relays.read, ...DEFAULT_RELAYS])

  // How far each relay has been read (net/person-pages.js), kept while the page is loaded: opened or looked at again,
  // each is asked only for what is newer. The list ends where a day could be missing.
  const mine = useMemo(() => ownBook(me), [me]), tags = useMemo(() => taggedBook(me), [me])
  const notes = useNoteStream(async show => {
    const getArticles = async () => {
      if (!navigator.onLine) return
      const since = ownSince(me, await readOwn(vault, me, [30023], 50)), startedAt = Math.floor(Date.now() / 1000)
      await syncOwnPage(vault, me, writeRelays, { kinds: [30023], limit: 50, since })
      if (anyConnected(writeRelays)) markOwnAsked(me, startedAt) // no relay connected: keep the old mark, ask the gap again
    }
    // Each relay's notes draw as they land: the list never waits on the slowest write relay.
    const [list] = await Promise.all([openOwnNotes(vault, me, writeRelays, { show, book: mine, limit: OPENING, sure: account.relays.listed?.length > 0 }), getArticles().catch(() => {})])
    setArticles(await readOwn(vault, me, [30023], 50))
    return pageState(mine, list)
  }, async () => pageState(mine, await ownOlder(vault, me, { book: mine })), [round, writeRelays.join()])
  const tagged = useNoteStream(async show => pageState(tags, await openTagged(me, readRelays, { show, book: tags })),
    async () => pageState(tags, await olderTagged(me, { book: tags })), [round, readRelays.join()])

  useEffect(() => { readOwn(vault, me, [30023], 50).then(setArticles).catch(() => {}) }, [])
  // Your listings, from the marketplace relays and your own: the Shop tab is always there, empty until you sell.
  useEffect(() => {
    let live = true
    setShop(null)
    ;(navigator.onLine ? fetchShop(me, writeRelays) : Promise.resolve([])).catch(() => []).then(l => live && setShop(l))
    // Songs you posted on Nostr (Audio plan B3): a Music tab only if there are some.
    if (navigator.onLine) personMusic(me, [...writeRelays, ...account.relays.read]).then(m => { if (live) { setSongs(m.songs); setPlaylists(m.lists) } })
    return () => { live = false }
  }, [round])
  const refresh = e => { e?.preventDefault(); setRound(r => r + 1) }
  // A look reads the list again from its first page, so only while the reader is at the top: further down it would
  // drop the pages scrolled through.
  const screen = useRef(null)
  // No timer: your new notes come live (below). Only when the page comes back to the front or online.
  useAutoLook(() => { if (scrollTopOf(feedScroller(screen.current)) < AT_TOP_PX && !notes.opening) refresh() }, { every: 0 })
  // Your notes from your write relays as you post them, from any app: saved to Haven's outbox, on top of the list.
  useEffect(() => watchProfile({
    pubkey: me, relays: writeRelays,
    save: evs => storeAll(vault.outbox, evs),
    onNotes: evs => notes.prepend(evs),
    onReopen: () => refresh(),
  }), [me, writeRelays.join()])

  // Profile tapped again while on it, from the tab bar or the sidebar: back to the top, and from the top, fetched
  // fresh, as the iPhone's tab does.
  useEffect(() => {
    const again = e => {
      const a = e.target.closest?.('a[href="#/profile"]')
      if (!a || a.closest(".profile-hud")) return
      const { route, arg } = parseHash(location.hash)
      if (route !== "profile" || (arg && arg !== me)) return
      e.preventDefault()
      if (scrollY > 0) scrollToTop(null)
      else refresh()
    }
    addEventListener("click", again, true)
    return () => removeEventListener("click", again, true)
  }, [])

  if (editing) return <EditProfile ctx={ctx} onClose={() => { setEditing(false); scrollTo({ top: 0 }) }} />
  return (
    <OutsideWeb.Provider value={outside}>
    <main class="screen" ref={screen}>
      {/* The phone's Profile toolbar: the Wallet on the left, Vault Mesh (a box's only) and Settings on the right, over the banner (iOS #3572). */}
      <header class="screen-head profile-hud">
        <a class="vault-pill-btn hud-accent" href="#/wallet" aria-label="Wallet" title="Wallet"><Icon d="M13 2L4 14h7l-1 8 9-12h-7z" fill /></a>
        <span class="hud-title" aria-hidden="true">Profile</span>
        <div class="vault-right">
          {BOX && <a class="vault-pill-btn hud-mesh" href="#/devices" aria-label="Vault Mesh" title="Vault Mesh"><MeshIcon /></a>}
          <a class="vault-pill-btn" href="#/settings" aria-label="Settings" title="Settings"><Icon d={GEAR} /></a>
        </div>
      </header>
      <ProfileHeader ctx={ctx} pubkey={me} follows={account.follows.filter(pk => web.inside(pk)).length} followsList={account.follows.filter(pk => web.inside(pk))} webKeys={webKeys} webReady={!!web.gate?.ready} signer={ctx.signer}>
        <div class="person-actions">
          {/* A read-only sign-in can't sign a kind 0, so it gets no Edit Profile. */}
          {!ctx.signer?.readOnly && <button type="button" class="follow-btn" onClick={() => { setEditing(true); scrollTo({ top: 0 }) }}><Icon d={PERSON} />Edit Profile</button>}
          <WotButton hint="Shows your web of trust" />
          <ShareProfileButton pubkey={me} own />
        </div>
      </ProfileHeader>
      <ProfileTabs notes={notes} tagged={tagged} articles={articles} shop={shop} songs={songs} lists={playlists} own pubkey={me} blocked={blocked} inside={web.inside} />
    </main>
    </OutsideWeb.Provider>
  )
}
