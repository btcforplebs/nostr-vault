// Someone else's profile (opened from Search): their kind 0, Follow / Unfollow, Message, Zap, Web of Trust, and the
// tabs (ProfileTabs.jsx): their notes, media, replies and reposts, the notes that tag them, and their articles. Notes
// come from their write relays and Haven /feed (net/person.js keeps fetched ones in memory); follows: net/follows.js.
import { useEffect, useMemo, useState } from "preact/hooks"
import { ProfileHeader } from "../components/ProfileHeader.jsx"
import { webKeysOf } from "../net/followers.js"
import { OutsideWeb, profileOutside, profileVeil } from "../components/outside-web.js"
import { OutsideWebBanner } from "../components/OutsideWebBanner.jsx"
import { ProfileTabs, useNoteStream } from "./ProfileTabs.jsx"
import { ZapButton, useWallet, useZapButtonOn } from "../components/ZapButton.jsx"
import { canZap } from "../net/post-buttons.js"
import { lightningOf } from "../net/zaps.js"
import { MoreMenu, UnblockDialog } from "../components/Moderation.jsx"
import { ShareProfileButton } from "../components/ShareProfile.jsx"
import { useBlocks } from "../components/useBlocks.js"
import { useWebTrust } from "../components/useWebTrust.js"
import { useProfile } from "../components/useProfile.js"
import { npubEncode } from "nostr-tools/nip19"
import { fetchProfiles } from "../net/profiles.js"
import { freshProfile } from "../net/profile-reach.js"
import { followsOf, relation, setFollow } from "../net/follows.js"
import { fetchPersonArticles, fetchPersonLists, fetchTagged, keepPersonNotes, olderPersonNotes, openPersonNotes, readPersonNotes, PERSON_PAGE } from "../net/person.js"
import { relayCursors } from "../net/person-pages.js"
import { watchProfile } from "../net/profile-live.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"
import { fetchShop } from "../net/profile-tabs.js"
import { notesGate, theirReadRelays, theirWriteRelays } from "../net/person-extras.js"
import { personMusic } from "../readers/nostr-playlists.js"
import { WOT_GLOBE } from "../components/wot-glyph.js"
import "../styles/person.css"

/** The opening read of what is kept for a profile (net/person.js memory plus the people store). */
const KEPT_READ = 300
const MESSAGE = "M21 12a8 8 0 0 1-11.6 7.1L4 20.5l1.4-5A8 8 0 1 1 21 12z"
/** The WoT tab's globe (TabBar), so the button and the tab read as one place (ProfileActions.trustWeb). */
export const WotButton = ({ pubkey, hint }) => (
  <a class="more-btn" href={pubkey ? `#/wot/${pubkey}` : "#/wot"} aria-label="Web of Trust" title={hint}>
    <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d={WOT_GLOBE} /></svg>
  </a>
)

export function PersonScreen({ ctx, pubkey }) {
  const { vault, account, session } = ctx
  const [lists, setLists] = useState(null) // { relays, contacts } once their lists came back
  const [articles, setArticles] = useState(null)
  const [shop, setShop] = useState(null)
  const [songs, setSongs] = useState(null)
  const [playlists, setPlaylists] = useState(null)
  const [status, setStatus] = useState("")
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const [unblocking, setUnblocking] = useState(false)
  const { blocked } = useBlocks(ctx)
  const web = useWebTrust(ctx)
  // Following, Followers and whoever the page brings in count or show only inside your web (outside-web.js).
  const webKeys = useMemo(() => webKeysOf(web.gate), [web.gate])
  const outside = useMemo(() => profileOutside(web.inside, pubkey), [web.gate, pubkey])
  const isBlocked = blocked.has(pubkey)
  // Someone outside your web: their notes wait behind a banner until Show anyway (audit item 7); per profile.
  const [shownFor, setShownFor] = useState(null)
  const veil = profileVeil({ blocked: isBlocked, inside: web.inside(pubkey), ready: !!web.gate.ready, shown: shownFor === pubkey })
  const p = useProfile(pubkey)
  const wallet = useWallet()
  const zapOn = useZapButtonOn()
  const name = p?.display_name || p?.name || npubEncode(pubkey).slice(0, 12) + "…"
  const hints = uniq([...account.relays.read, ...DEFAULT_RELAYS])
  // Their relay list and follow list, asked for once; the notes, Tagged and Articles all wait on it.
  // The defaults and the index relays (fetchPersonLists adds them), not your own read relays: inboxes rate-limited it.
  const listsP = useMemo(() => (navigator.onLine ? fetchPersonLists(pubkey, []) : Promise.reject(new Error("offline")))
    .catch(() => ({ relays: { read: DEFAULT_RELAYS, write: DEFAULT_RELAYS }, contacts: undefined })), [pubkey])
  // The tabs that aren't showing ask once the notes are drawn (or EXTRAS_WAIT_MS), so on a slow line their ~30 asks
  // don't stand in front of the notes' own (net/person-extras.js). The component is keyed by pubkey.
  const [afterNotes] = useState(() => notesGate())

  useEffect(() => {
    let live = true
    setShop(null)
    setSongs(null)
    setPlaylists(null)
    // Every relay at once for this one name: the index relays first held it 1.5 s whenever one hung (audit #4).
    const named = fetchProfiles(vault, [pubkey], uniq([...hints, ...PROFILE_RELAYS]), { everyRelay: true }).catch(() => {})
    // Then the relays their 10002 says they write to and the profile indexers: an author with few relays has the
    // newest copy there only (net/profile-reach.js). The newest copy anywhere wins.
    Promise.all([listsP, named]).then(([l]) => live && navigator.onLine && freshProfile(ctx, pubkey, { theirWrite: l.relays?.write ?? [] })).catch(() => {})
    listsP.then(l => {
      if (!live) return
      setLists(l)
      // Lists kept from before, or a kind 3 slower than the 10002: the newer copy replaces them once it is in.
      l.fresh?.then(f => live && setLists(f))
    })
    // As the iPhone's ProfileExtrasLoader, so the Articles, Shop and Music tabs show only if there are some; after the
    // first notes are drawn.
    Promise.all([listsP, afterNotes.p]).then(([l]) => {
      if (!live || !navigator.onLine) return
      fetchPersonArticles(pubkey, l.relays.write).catch(() => []).then(a => live && setArticles(a))
      // Their listings (SellerListingsLoader): the Shop tab shows only if they sell something.
      fetchShop(pubkey, l.relays.write).catch(() => []).then(s => live && setShop(s))
      // Songs they posted on Nostr (Audio plan B3): their write relays and the defaults, not your own read relays
      // (inboxes, which rate-limited these asks: "no one should be making so many requests").
      personMusic(pubkey, theirWriteRelays(l)).then(m => { if (live) { setSongs(m.songs); setPlaylists(m.lists) } })
    })
    return () => { live = false }
  }, [pubkey])

  // Each relay's own point to page back from (net/person-pages.js), made again on every opening load.
  const cursors = useMemo(() => relayCursors(), [pubkey])
  const notes = useNoteStream(async show => {
    cursors.clear()
    // Everything kept for them (this page load's pages and the people store's), not only the newest page: someone who
    // mostly replies has their own notes further back, and the Notes tab should show those at once.
    const cached = await readPersonNotes(vault, pubkey, { limit: KEPT_READ })
    show(cached)
    if (!navigator.onLine) { setStatus(cached.length ? "Offline: showing saved notes" : "Offline"); return cached }
    try {
      const got = await openPersonNotes(vault, pubkey, listsP, { show, cursors, limit: Math.max(PERSON_PAGE, cached.length) })
      setStatus("")
      return got
    } catch (e) { setStatus(`Couldn't load notes: ${e?.message ?? e}`); return cached }
  }, until => olderPersonNotes(vault, pubkey, cursors, until, { online: navigator.onLine }), [pubkey])
  useEffect(() => { if (notes.items.length || !notes.opening) afterNotes.go() }, [notes.items.length, notes.opening])
  // Their read relays (NIP-65 sends mentions there) and the defaults; not your own read relays.
  const tagRelays = async () => theirReadRelays(await listsP)
  const tagged = useNoteStream(async () => (navigator.onLine ? (await afterNotes.p, fetchTagged(pubkey, await tagRelays(), { newerOnly: true })) : []),
    async until => (navigator.onLine ? fetchTagged(pubkey, await tagRelays(), { until }) : []), [pubkey])

  // Their new notes while you are on their profile, from their write relays and the defaults (net/profile-live.js):
  // kept with what this page fetched, not in Haven (person.js), and put on top of the list.
  useEffect(() => {
    let close = null, live = true
    // Opened once the first notes are drawn, as the hidden tabs are.
    Promise.all([listsP, afterNotes.p]).then(([l]) => {
      if (!live) return
      close = watchProfile({
        pubkey, relays: uniq([...l.relays.write, ...DEFAULT_RELAYS]),
        onNotes: evs => { keepPersonNotes(pubkey, evs); notes.prepend(evs) },
        onReopen: () => notes.reload(),
      })
    })
    return () => { live = false; close?.() }
  }, [pubkey])

  const iFollow = account.follows.includes(pubkey)
  const followsMe = followsOf(lists?.contacts).includes(session.pubkey)
  // Follow as the iPhone's FeedProfileCard: the button changes at once, a toast says so once the list is out, and a tap
  // made while your own follow list is still loading waits for it (nothing safe to build on before) and then runs.
  const [want, setWant] = useState(null) // the follow state asked for and not yet in your list, or null
  const [toast, setToast] = useState("")
  const shown = want ?? iFollow
  const run = async follow => {
    setBusy(true); setErr("")
    try {
      await setFollow({ vault, signer: ctx.signer, pubkey: session.pubkey, target: pubkey, follow,
        readRelays: account.relays.read, writeRelays: account.relays.write, ownRelays: account.relays.listed, known: account.contacts, appCount: account.follows.length })
      await ctx.reloadAccount()
      setToast(follow ? `Following ${name}` : `Unfollowed ${name}`)
    } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy(false); setWant(null) }
  }
  const toggle = () => {
    if (busy) return
    const follow = !shown
    setWant(follow)
    if (account.loaded) run(follow)
  }
  // The queued tap, once your follow list has been read.
  useEffect(() => { if (account.loaded && want != null && !busy) run(want) }, [account.loaded])
  useEffect(() => { if (!toast) return; const t = setTimeout(() => setToast(""), 2500); return () => clearTimeout(t) }, [toast])
  const label = shown ? "Unfollow" : "Follow"
  const waiting = busy && ctx.signer.method === "nip46" ? "Waiting for your signer…" : want != null && !account.loaded ? "Waiting for your follow list…" : ""

  return (
    <OutsideWeb.Provider value={outside}>
    <main class="screen">
      <ProfileHeader ctx={ctx} pubkey={pubkey} you={false} relation={relation(iFollow, followsMe)} follows={lists?.contacts ? followsOf(lists.contacts).filter(pk => web.inside(pk)).length : null} followsList={lists?.contacts ? followsOf(lists.contacts).filter(pk => web.inside(pk)) : null} webKeys={webKeys} webReady={!!web.gate?.ready} signer={ctx.signer}>
        <div class="person-actions">
          {/* Until the user's own list has been read there is nothing safe to build a new one on. */}
          <button class={shown ? "follow-btn on" : "follow-btn"} disabled={busy || ctx.signer?.readOnly} onClick={toggle} aria-busy={busy || want != null || undefined} aria-pressed={shown}>
            <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true">
              <circle cx="9" cy="8" r="4" /><path d="M2 21c0-3.9 3.1-7 7-7s7 3.1 7 7" />{shown ? <path d="M17 11h6" /> : <path d="M20 8v6M17 11h6" />}
            </svg>
            {label}
          </button>
          <a class="follow-btn" href={`#/dm/${pubkey}`}>
            <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linejoin="round" aria-hidden="true"><path d={MESSAGE} /></svg>
            Message
          </a>
          {/* Only when you can zap (a wallet, zap buttons on, a sign-in that signs) and they have an address to pay to. */}
          {canZap({ wallet, readOnly: ctx.signer?.readOnly, on: zapOn }) && !!lightningOf(p) && <ZapButton pubkey={pubkey} />}
          <WotButton pubkey={pubkey} hint="Shows how you're connected to them" />
          <ShareProfileButton pubkey={pubkey} />
          <MoreMenu pubkey={pubkey} className="more-btn" />
        </div>
        {waiting && <p class="muted small person-waiting" role="status">{waiting}</p>}
        {err && <p class="error person-error" role="alert">{err}</p>}
      </ProfileHeader>
      {isBlocked && (
        <div class="blocked-banner" role="status">
          <span>You blocked {name}, so their notes are hidden.</span>
          <button type="button" class="small" onClick={() => setUnblocking(true)}>Unblock</button>
          {unblocking && <UnblockDialog ctx={ctx} pubkey={pubkey} name={name} onClose={() => setUnblocking(false)} />}
        </div>
      )}
      {toast && <div class="person-toast" role="status">{toast}</div>}
      {veil === "banner" && <OutsideWebBanner name={name} onShow={() => setShownFor(pubkey)} />}
      {veil === "checking" && <div class="status-line">Checking your web…</div>}
      {status && veil === "tabs" && <div class="status-line">{status}</div>}
      {veil === "tabs" && <ProfileTabs notes={notes} tagged={tagged} articles={articles} shop={shop} songs={songs} lists={playlists} pubkey={pubkey} blocked={blocked} inside={web.inside} />}
    </main>
    </OutsideWeb.Provider>
  )
}
