// "From your follows" at the top of the Music tab (Audio plan B3; iPhone NostrMusicSection, Android
// NostrMusicSection.kt): songs the people you follow posted on Nostr, newest first, eight then Show all. Hidden while
// there are none. Read once per account and follow set for ten minutes (nostr-music.js followsSongs).
import { useEffect, useState } from "preact/hooks"
import { Tracks } from "./MusicScreen.jsx"
import { followsSongs, songItem, visibleSongs, withoutWavlake } from "./nostr-music.js"
import { DEFAULT_RELAYS } from "../net/pool.js"

const SHORT = 8
const FRESH_MS = 10 * 60_000
let held = null // { key, at, songs: Promise }

export function NostrMusicSection({ ctx, blocked, wavlakeIds }) {
  const follows = ctx.account?.follows ?? []
  const read = ctx.account?.relays?.read?.length ? ctx.account.relays.read : DEFAULT_RELAYS
  const key = `${ctx.session?.pubkey}|${follows.length}|${follows[0] ?? ""}`
  const [songs, setSongs] = useState([])
  const [all, setAll] = useState(false)
  useEffect(() => {
    if (!follows.length) { setSongs([]); return }
    let live = true
    if (held?.key !== key || Date.now() - held.at > FRESH_MS) {
      held = { key, at: Date.now(), songs: followsSongs({ vault: ctx.vault, follows, readRelays: read }).catch(() => []) }
    }
    held.songs.then(s => live && setSongs(s))
    return () => { live = false }
  }, [key])
  const shown = withoutWavlake(visibleSongs(songs, blocked), wavlakeIds)
  if (!shown.length) return null
  const items = shown.map(s => songItem(s))
  return (
    <section class="nostr-follows" aria-label="From your follows">
      <h3 class="music-head music-head-row">From your follows
        {items.length > SHORT && <button type="button" class="link small" onClick={() => setAll(!all)}>{all ? "Show less" : `Show all ${items.length}`}</button>}
      </h3>
      <Tracks tracks={all ? items : items.slice(0, SHORT)} />
    </section>
  )
}

/** For tests: forget the held load. */
export const forgetFollowsSongs = () => { held = null }
