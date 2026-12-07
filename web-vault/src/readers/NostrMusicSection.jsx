// "From your follows" at the top of the Music tab (Audio plan B3; iPhone NostrMusicSection, Android
// NostrMusicSection.kt): songs the people you follow posted on Nostr, newest first, eight then Show all. Hidden while
// there are none. Read once per account and follow set for ten minutes (nostr-music.js followsSongs). Under it, their
// playlists (kind 34139, nostr-playlists.js): pressing one opens its songs in the playlist's own order. Your own songs
// are in it, and one you publish goes in at once (net/published-events.js) and the next visit reads again. Each row
// has a Zap, or says the artist can't take zaps (SongRowZap.jsx).
import { useEffect, useState } from "preact/hooks"
import { Tracks } from "./MusicScreen.jsx"
import { followsSongs, ownMusicRelays, songItem, visibleSongs, withoutWavlake } from "./nostr-music.js"
import { heldFollows, insertPublished } from "./follows-songs-hold.js"
import { followsPlaylists, playlistSongs } from "./nostr-playlists.js"
import { SongRowZap } from "./SongRowZap.jsx"
import { SongShareMenu } from "./SongShareMenu.jsx"
import { DEFAULT_RELAYS } from "../net/pool.js"
import { onPublished } from "../net/published-events.js"
import { fetchProfiles } from "../net/profiles.js"

const SHORT = 8

export function NostrMusicSection({ ctx, blocked, wavlakeIds }) {
  const follows = ctx.account?.follows ?? []
  const me = ctx.session?.pubkey ?? null
  const read = ctx.account?.relays?.read?.length ? ctx.account.relays.read : DEFAULT_RELAYS
  const key = `${me}|${follows.length}|${follows[0] ?? ""}`
  const [songs, setSongs] = useState([])
  const [lists, setLists] = useState([])
  const [all, setAll] = useState(false)
  useEffect(() => {
    if (!follows.length && !me) { setSongs([]); setLists([]); return }
    let live = true
    const args = { vault: ctx.vault, follows, readRelays: read }
    const held = heldFollows(key, () => ({
      lists: followsPlaylists(args).catch(() => []),
      songs: followsSongs({ ...args, me, ownRelays: ownMusicRelays(ctx.account?.relays?.write) }).catch(() => []),
    }))
    held.songs.then(s => live && setSongs(s))
    held.lists.then(l => live && setLists(l))
    const off = onPublished(ev => { insertPublished(ev, key)?.songs.then(s => live && setSongs(s)) })
    return () => { live = false; off() }
  }, [key])
  // The artists' profiles in one ask, so each row knows whether its artist takes zaps.
  const [checked, setChecked] = useState(false)
  useEffect(() => {
    const pks = [...new Set(songs.map(s => s.pubkey))]
    if (!pks.length) return
    let live = true
    setChecked(false)
    fetchProfiles(ctx.vault, pks, read, { save: false }).catch(() => {}).then(() => live && setChecked(true))
    return () => { live = false }
  }, [songs])
  const shown = withoutWavlake(visibleSongs(songs, blocked), wavlakeIds)
  const items = shown.map(s => songItem(s))
  const playlists = lists.filter(l => !blocked?.has(l.pubkey))
  if (!items.length && !playlists.length) return null
  return (
    <>
      {items.length > 0 && <section class="nostr-follows" aria-label="From your follows">
        <h3 class="music-head music-head-row">From your follows
          {items.length > SHORT && <button type="button" class="link small" onClick={() => setAll(!all)}>{all ? "Show less" : `Show all ${items.length}`}</button>}
        </h3>
        <Tracks tracks={all ? items : items.slice(0, SHORT)} extra={t => <><SongRowZap track={t} checked={checked} /><SongShareMenu address={t.source.id} title={t.title} artist={t.artist} /></>} />
      </section>}
      {playlists.length > 0 && <FollowsPlaylists lists={playlists} songs={songs} relays={read} blocked={blocked} />}
    </>
  )
}

/** "Playlists from your follows": pressing one shows its songs (blocks and mutes apply) in its own order. */
function FollowsPlaylists({ lists, songs, relays, blocked }) {
  const [open, setOpen] = useState(null) // address
  const [tracks, setTracks] = useState(null)
  useEffect(() => {
    const list = lists.find(l => l.address === open)
    if (!list) { setTracks(null); return }
    let live = true
    setTracks(null)
    playlistSongs(list, songs, relays).then(s => live && setTracks(visibleSongs(s, blocked).map(x => songItem(x)))).catch(() => live && setTracks([]))
    return () => { live = false }
  }, [open, songs])
  return (
    <section class="nostr-follows" aria-label="Playlists from your follows">
      <h3 class="music-head">Playlists from your follows</h3>
      <ul class="nostr-playlists">{lists.map(l => (
        <li key={l.address}>
          <button type="button" class="music-track" aria-expanded={open === l.address} onClick={() => setOpen(open === l.address ? null : l.address)}>
            <span class="music-cover">{l.art ? <img src={l.art} alt="" loading="lazy" referrerpolicy="no-referrer" /> : <div class="music-art small" />}</span>
            <span class="music-track-text"><span class="music-track-title">{l.title}</span><span class="muted small">{l.refs.length === 1 ? "1 song" : `${l.refs.length} songs`}</span></span>
          </button>
          {open === l.address && (tracks == null ? <p class="muted small">Loading…</p>
            : tracks.length ? <Tracks tracks={tracks} numbered /> : <p class="empty">None of these songs could be found.</p>)}
        </li>
      ))}</ul>
    </section>
  )
}

/** For tests: forget the held load. */
export { forgetFollowsSongs } from "./follows-songs-hold.js"
