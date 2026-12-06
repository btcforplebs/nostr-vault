// A profile's Music tab (Logen 2026-12-06, RESEARCH NV_PROFILE_MUSIC §4 B): their albums or playlists (kind 34139,
// readers/nostr-playlists.js profileShelf) as a row of covers, then all their songs. Pressing a cover opens its songs
// in the album's own order under the row; pressing a song plays the album from there.
import { useState } from "preact/hooks"
import { Row, Tracks } from "../readers/MusicScreen.jsx"
import { songItem } from "../readers/nostr-music.js"

const count = n => (n === 1 ? "1 song" : `${n} songs`)

/** `shelf` from profileShelf, `tracks` their songs as player items. */
export function ProfileMusic({ shelf, tracks }) {
  const [open, setOpen] = useState(null) // a list's address
  const lists = shelf?.lists ?? []
  const list = lists.find(l => l.address === open)
  return (
    <>
      {lists.length > 0 && <section class="profile-albums" aria-label={shelf.label}>
        <h3 class="music-head">{shelf.label}</h3>
        <Row items={lists.map(l => ({ key: l.address, title: l.title, sub: count(l.tracks.length), art: l.art,
          open: () => setOpen(open === l.address ? null : l.address) }))} />
        {list && <section class="profile-album" aria-label={list.title}>
          <h3 class="music-head music-head-row">{list.title}<button type="button" class="link small" onClick={() => setOpen(null)}>Close</button></h3>
          <Tracks tracks={list.tracks.map(s => songItem(s))} numbered />
        </section>}
      </section>}
      {lists.length > 0 && <h3 class="music-head">Songs</h3>}
      <Tracks tracks={tracks} />
    </>
  )
}
