// "Listening now" at the top of the Music tab (gruuv fit item 5; iPhone and Android ListeningNow): what your follows
// are playing, from their music status (nostr-now-playing.js). Hidden while nobody is. Read once per account and
// follow set, again after two minutes. Pressing one opens their profile.
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName } from "../components/NoteCard.jsx"
import { fetchProfiles } from "../net/profiles.js"
import { DEFAULT_RELAYS } from "../net/pool.js"
import { followsNowPlaying, visibleNowPlaying } from "./nostr-now-playing.js"

const FRESH_MS = 2 * 60_000
const MAX = 12
let held = null // { key, at, list: Promise }

export function NostrListeningNow({ ctx, blocked }) {
  const follows = ctx.account?.follows ?? []
  const read = ctx.account?.relays?.read?.length ? ctx.account.relays.read : DEFAULT_RELAYS
  const key = `${ctx.session?.pubkey}|${follows.length}|${follows[0] ?? ""}`
  const [list, setList] = useState([])
  useEffect(() => {
    if (!follows.length) { setList([]); return }
    let live = true
    if (held?.key !== key || Date.now() - held.at > FRESH_MS) {
      held = { key, at: Date.now(), list: followsNowPlaying({ vault: ctx.vault, follows, readRelays: read }).catch(() => []) }
    }
    held.list.then(l => {
      if (!live) return
      setList(l)
      if (l.length) fetchProfiles(ctx.vault, l.slice(0, MAX).map(p => p.pubkey), read, { save: false }).catch(() => {})
    })
    return () => { live = false }
  }, [key])
  const shown = visibleNowPlaying(list, blocked).slice(0, MAX)
  if (!shown.length) return null
  return (
    <section class="nostr-listening" aria-label="Listening now">
      <h3 class="music-head">Listening now</h3>
      <ul class="nostr-listening-list">{shown.map(p => (
        <li key={p.pubkey}>
          <a class="music-track" href={`#/profile/${p.pubkey}`}>
            <Avatar pubkey={p.pubkey} size={36} />
            <span class="music-track-text"><span class="music-track-title"><AuthorName pubkey={p.pubkey} /></span><span class="muted small">♪ {p.text}</span></span>
          </a>
        </li>
      ))}</ul>
    </section>
  )
}

/** For tests: forget the held load. */
export const forgetListeningNow = () => { held = null }
