// Music in a group voice room (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md "Narrowed scope", Logen go 3dd8ce73): "Play
// music" picks one of your own songs or an audio file from your Vault and mixes it into your microphone
// (net/room-music.js), so the room hears it as you and your face lights up; your mic stays as it was, and Stop ends it.
// Everyone else sees "▶ Name · song" (the nv.nowplaying data message, net/room-nowplaying.js); one tap loads the song
// in the Music player, paused, while the room keeps playing (readers/player-guard.js). Styles: styles/group-voice.css.
import { useEffect, useRef, useState } from "preact/hooks"
import { AuthorName } from "./NoteCard.jsx"
import { useQuote } from "./QuotedNote.jsx"
import { currentRoom } from "../net/groups-voice.js"
import { linkTarget } from "../net/room-nowplaying.js"
import { audioBlobs, blobChoice, ownSongs, songChoice, urlItem } from "../net/room-music-pick.js"
import { ownMusicRelays, parseSong, personSongs, SONG_KINDS, songItem } from "../readers/nostr-music.js"
import { playList } from "../readers/player.js"
import { mediaServers } from "../net/upload.js"
import { withBox } from "../box/box-media.js"
import { listBlobs } from "../net/blossom-gallery.js"
import { keepMedia, keptMedia, needsAsking } from "../screens/BlossomGallery.jsx"
import { DEFAULT_RELAYS } from "../net/pool.js"

/** The room's music line: ours with Stop, else the newest other person's (not someone blocked), else Play music.
 *  `room`: the live room state; `listenOnly`: no Play music. */
export function RoomMusic({ ctx, room, listenOnly, blocked }) {
  const [picking, setPicking] = useState(false)
  const [why, setWhy] = useState("")
  const [busy, setBusy] = useState(false)
  const mine = room?.music
  const theirs = (room?.nowPlaying ?? []).find(p => !blocked?.has?.(p.from))
  const play = async choice => {
    setPicking(false); setBusy(true); setWhy("")
    const r = await currentRoom()?.playMusic(choice)
    setBusy(false)
    if (r) setWhy(r)
  }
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
      <button type="button" class="small" disabled={busy} onClick={() => { setWhy(""); setPicking(true) }}>{busy ? "Starting…" : "Play music"}</button>
      {why && <span class="status-line error small" role="alert">{why}</span>}
      {picking && <MusicPicker ctx={ctx} onPick={play} onClose={() => setPicking(false)} />}
    </div>
  )
}

/** "▶ Name · song", one tap = the song in the Music player, loaded and paused (the room holds the player). */
function TheirMusic({ entry }) {
  const target = linkTarget(entry.link)
  const ev = useQuote(target?.kind === "song" ? target.ref : { type: "none" }, true, target?.kind !== "song")
  const song = ev && SONG_KINDS.includes(ev.kind) ? parseSong(ev) : null
  const title = target?.kind === "url" ? target.name : song?.title ?? (ev === null ? "a song" : "…")
  const open = () => {
    if (target?.kind === "url") playList([urlItem(target.url, target.name, entry.from)], 0)
    else if (song && !song.deleted) playList([songItem(song)], 0)
  }
  const can = target?.kind === "url" || (song && !song.deleted)
  return (
    <div class="room-music room-music-theirs">
      <button type="button" class="link room-music-line" disabled={!can} onClick={open} title="Open in the Music player (it plays after you leave the room)">
        <span aria-hidden="true">▶</span> <AuthorName pubkey={entry.from} /> · {title}
      </button>
    </div>
  )
}

/** Your songs and your Vault's audio files; a tap plays one into the room. */
function MusicPicker({ ctx, onPick, onClose }) {
  const ref = useRef(null)
  const me = ctx?.session?.pubkey ?? ""
  const write = ctx?.account?.relays?.write ?? []
  const [songs, setSongs] = useState(null)
  const [files, setFiles] = useState(() => { const k = keptMedia(me); return k?.found?.done ? audioBlobs(k.found.blobs) : null })
  useEffect(() => { const d = ref.current; if (d && !d.open) d.showModal?.(); return () => d?.open && d.close() }, [])
  useEffect(() => {
    let live = true
    const read = ctx?.account?.relays?.read?.length ? ctx.account.relays.read : DEFAULT_RELAYS
    ;(async () => {
      const local = await Promise.resolve(ctx?.vault?.feed?.query?.({ kinds: SONG_KINDS, authors: [me] })).catch(() => []) ?? []
      const remote = await personSongs(me, [...ownMusicRelays(write), ...read]).catch(() => [])
      const fromVault = ownSongs(local, me)
      const by = new Map([...fromVault, ...remote].map(s => [s.address, s]))
      if (live) setSongs([...by.values()].filter(s => !s.deleted).sort((a, b) => b.createdAt - a.createdAt))
    })()
    if (needsAsking(keptMedia(me))) (async () => {
      const servers = withBox(await mediaServers(ctx).catch(() => []))
      const r = await listBlobs(servers, me, { ctx })
      keepMedia(me, { servers, found: { ...r, done: true }, at: Date.now() })
      if (live) setFiles(audioBlobs(r.blobs))
    })().catch(() => live && setFiles([]))
    return () => { live = false }
  }, [me])
  const choices = [
    ...(songs ?? []).map(s => songChoice(s, write)),
    ...(files ?? []).map(blobChoice),
  ]
  const loading = songs === null || files === null
  return (
    <dialog ref={ref} class="mod-dialog room-music-picker" aria-label="Play music into the room" onClose={onClose}
      onCancel={e => { e.preventDefault(); onClose() }} onClick={e => { e.stopPropagation(); if (e.target === ref.current) onClose() }}>
      <div class="mod-body">
        <header class="room-music-head">
          <h3>Play music</h3>
          <button type="button" class="small" onClick={onClose}>Cancel</button>
        </header>
        <p class="muted small">The room hears it as you. Your microphone stays as it is. Headphones sound best.</p>
        {!choices.length && !loading && <p class="muted">No songs or audio files in your Vault yet.</p>}
        <ul class="room-music-choices">
          {choices.map(c => (
            <li key={c.key}>
              <button type="button" class="room-music-choice" onClick={() => onPick(c)}>
                <span class="room-music-title">{c.title}</span>{c.artist && <span class="muted small"> · {c.artist}</span>}
              </button>
            </li>
          ))}
        </ul>
        {loading && <p class="muted small" role="status">Looking in your Vault…</p>}
      </div>
    </dialog>
  )
}
