// A Nostr song quoted in a note (nostr:naddr of a 36787 / 31337; Apple NostrSongQuoteCard #3221, Android twin): its
// art, title, artist, length and a play/pause button, instead of its lyrics as text. A tap plays it (the floating
// player takes over from there); the Share menu sits beside it. `load` false (a stranger's card in the Vault lists):
// no art, so their image host never sees your IP.
import { useEffect, useState } from "preact/hooks"
import { songItem } from "./nostr-music.js"
import { current, onPlayer, playList, playerState } from "./player.js"
import { clock } from "./wavlake.js"
import { SongShareMenu } from "./SongShareMenu.jsx"
import { useProfile } from "../components/useProfile.js"
if (import.meta.env) import("./readers.css")

export function SongQuoteCard({ song, load = true }) {
  const [s, setS] = useState(playerState)
  useEffect(() => onPlayer(setS), [])
  const profile = useProfile(song.pubkey)
  const artist = song.artist?.trim() || profile?.name || "Nostr"
  const item = songItem(song, artist)
  const on = current(s)?.id === item.id
  const playing = on && s.playing
  const play = e => { e.stopPropagation(); playList([item], 0) }
  return (
    <div class={`quote song-quote${on ? " on" : ""}`} role="group" aria-label={`Song: ${song.title} by ${artist}`}>
      <button type="button" class="song-quote-play" onClick={play} aria-label={`${playing ? "Pause" : "Play"} ${song.title} by ${artist}`}>
        <span class="song-quote-art">
          {load && song.art ? <img src={song.art} alt="" loading="lazy" referrerpolicy="no-referrer" /> : <span class="music-art" />}
          <span class="song-quote-glyph" aria-hidden="true">{playing ? "▮▮" : "▶"}</span>
        </span>
        <span class="song-quote-text">
          <span class="song-quote-title">{song.title}</span>
          <span class="muted small">{artist}{song.duration ? ` · ${clock(song.duration)}` : ""}</span>
        </span>
      </button>
      <SongShareMenu address={song.address} title={song.title} artist={artist} />
    </div>
  )
}
