// Music in a group voice room (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md "Narrowed scope", Logen go 3dd8ce73; step 2 Tod
// a04a8bbd): "Play music" opens the Audio feed's Music tab, where every song (and Now Playing) has "Play in room"
// (components/PlayInRoom.jsx), which mixes it into your microphone (net/room-music.js); Android #3820 does the same.
// The room keeps going behind the mini bar. Everyone else sees "▶ Name · song" (the nv.nowplaying data message,
// net/room-nowplaying.js); one tap loads the song in the Music player, paused, while the room keeps playing
// (readers/player-guard.js). Styles: styles/group-voice.css.
import { useEffect, useState } from "preact/hooks"
import { MessageName } from "./MessageName.jsx"
import { useQuote } from "./QuotedNote.jsx"
import { currentRoom } from "../net/groups-voice.js"
import { linkTarget } from "../net/room-nowplaying.js"
import { urlItem, wavlakeTrackId } from "../net/room-music-pick.js"
import { parseSong, SONG_KINDS, songItem } from "../readers/nostr-music.js"
import { playList } from "../readers/player.js"
import { saveAudioTab } from "../readers/audio-tabs.js"
import { track as wavlakeTrack } from "../readers/wavlake.js"

/** Where Play music goes: the Audio feed, on its Music tab. */
export const AUDIO_FEED_HASH = "#/feed?feed=music"

/** The room's music line: ours with Stop, else the newest other person's (not someone blocked), else Play music.
 *  `room`: the live room state; `listenOnly`: no Play music. `openAudio`: for tests, how the Audio tab opens. */
export function RoomMusic({ room, listenOnly, blocked, openAudio = openAudioTab }) {
  const mine = room?.music
  const theirs = (room?.nowPlaying ?? []).find(p => !blocked?.has?.(p.from))
  if (mine) return (
    <div class="room-music room-music-mine" role="status">
      <span class="room-music-line"><span aria-hidden="true">▶</span> You · {mine.title || "Music"}</span>
      <button type="button" class="small" onClick={() => currentRoom()?.stopMusic()}>Stop</button>
    </div>
  )
  if (theirs) return <TheirMusic key={theirs.from + theirs.link} entry={theirs} />
  if (listenOnly) return null
  return (
    <div class="room-music">
      <button type="button" class="small" onClick={openAudio} title="Pick any song in Audio and press Play in room">Play music</button>
    </div>
  )
}

/** The Audio feed on Music; the room stays live behind the mini bar. */
export function openAudioTab() {
  saveAudioTab("music")
  globalThis.location.hash = AUDIO_FEED_HASH
}

/** "▶ Name · song", one tap = the song in the Music player, loaded and paused (the room holds the player). A
 *  wavlake.com track page (what Android sends for a Wavlake song) is read from Wavlake. */
function TheirMusic({ entry }) {
  const target = linkTarget(entry.link)
  const ev = useQuote(target?.kind === "song" ? target.ref : { type: "none" }, true, target?.kind !== "song")
  const song = ev && SONG_KINDS.includes(ev.kind) ? parseSong(ev) : null
  const wlId = target?.kind === "url" ? wavlakeTrackId(target.url) : null
  const [wl, setWl] = useState(undefined) // undefined: reading, null: not found
  useEffect(() => {
    if (!wlId) return
    let live = true
    wavlakeTrack(wlId).then(t => live && setWl(t), () => live && setWl(null))
    return () => { live = false }
  }, [wlId])
  const title = wlId ? wl?.title ?? (wl === null ? "a Wavlake song" : "…")
    : target?.kind === "url" ? target.name : song?.title ?? (ev === null ? "a song" : "…")
  const open = () => {
    if (wlId) { if (wl) playList([wl], 0) }
    else if (target?.kind === "url") playList([urlItem(target.url, target.name, entry.from)], 0)
    else if (song && !song.deleted) playList([songItem(song)], 0)
  }
  const can = wlId ? !!wl : target?.kind === "url" || (song && !song.deleted)
  return (
    <div class="room-music room-music-theirs">
      <button type="button" class="link room-music-line" disabled={!can} onClick={open} title="Open in the Music player (it plays after you leave the room)">
        <span aria-hidden="true">▶</span> <MessageName pubkey={entry.from} /> · {title}
      </button>
    </div>
  )
}
