// Now Playing, full screen (the iPhone's NowPlayingView): the cover blown up and blurred behind, the cover, title,
// artist and album as links into Music, a seek bar with times, shuffle / previous / play-pause / next / repeat, Up Next,
// and the song's Wavlake page. A minimized live stream shows LIVE, play/pause and a way back to its window instead;
// a minimized video its seek bar, play/pause and "Back to the video".
// Escape or ⌄ closes it.
import { useEffect, useRef, useState } from "preact/hooks"
import { AuthorName } from "../components/NoteCard.jsx"
import * as wl from "./wavlake.js"
import { UpNext } from "./UpNext.jsx"
import { ArtistZap } from "./ArtistZap.jsx"
import { AudioComments } from "./AudioComments.jsx"
import { AudioZap } from "./AudioZap.jsx"
import { SongShareMenu } from "./SongShareMenu.jsx"
import { SongZapSplit } from "./SongZapSplit.jsx"
import { playerTarget } from "./audio-comments.js"
import { DOWN, Glyph, QUEUE, REPEAT, REPEAT_LABEL, SHUFFLE } from "./PlayerIcons.jsx"
import { current, cycleRepeat, cycleSpeed, hasNext, next, previous, seek, skip, stop, toggle, toggleShuffle } from "./player.js"
import { SKIP_BACK, SKIP_FORWARD, allowsSpeed, skipsBySeconds, speedLabel } from "./audio-playback.js"
import { backToVideo } from "./VideoReopen.jsx"
import { PlayInRoom } from "../components/PlayInRoom.jsx"

/** The pages the artist and album links open: { artist } / { album } in the shape MusicScreen's pages take. */
export function pagesOf(t) {
  return {
    artist: t.artistId ? { type: "artist", artist: { id: t.artistId, name: t.artist, art: t.artistArt ?? null, npub: t.artistNpub ?? null } } : null,
    album: t.albumId ? { type: "album", album: { id: t.albumId, title: t.albumTitle ?? "Album", art: t.art, artist: t.artist, artistId: t.artistId ?? null, year: null } } : null,
  }
}

export function NowPlaying({ state: s, onClose, onOpen, onOpenLive }) {
  const t = current(s)
  const [queue, setQueue] = useState(false)
  // Comments and a split zap stay with the song they were opened on, even when the next one starts (web bug hunt
  // 2026-12-22, #10): the track they are for, or null when closed.
  const [comments, setComments] = useState(null)
  const [splitOf, setSplitOf] = useState(null)
  const box = useRef(null)
  useEffect(() => {
    box.current?.focus()
    const key = e => { if (e.key === "Escape") onClose() }
    addEventListener("keydown", key)
    return () => removeEventListener("keydown", key)
  }, [])
  if (!t) return null
  const total = s.duration || t.duration || 0
  const { artist, album } = pagesOf(t)
  // Episodes and web pages skip by seconds (Audio plan B2); songs keep shuffle / previous / next / repeat.
  const talk = skipsBySeconds(t)
  const song = !t.live && !t.video && !talk
  const about = x => playerTarget(x)?.value
  const zapped = splitOf ?? t
  return (
    <div class="now-playing" role="dialog" aria-modal="true" aria-label="Now Playing" tabindex="-1" ref={box}>
      {t.art && <img class="now-playing-backdrop" src={t.art} alt="" aria-hidden="true" referrerpolicy="no-referrer" />}
      <div class="now-playing-body">
        <div class="now-playing-top">
          <button type="button" class="icon" onClick={onClose} aria-label="Close Now Playing"><Glyph d={DOWN} size={26} /></button>
          <span class="muted small">{t.live ? "Live stream" : t.video ? "Video" : "Now Playing"}</span>
          {/* A Wavlake song links its Wavlake page; a Nostr song only its own page (a paywalled preview's), never a made-up one. */}
          {!song || (t.source?.kind === "nostrTrack" && !t.pageUrl) ? <span class="now-playing-spacer" />
            : <a class="small" href={t.source?.kind === "nostrTrack" ? t.pageUrl : wl.trackPage(t.id)} target="_blank" rel="noopener noreferrer" aria-label="Open on Wavlake">Wavlake ↗</a>}
        </div>
        {t.art ? <img class="now-playing-art" src={t.art} alt="" referrerpolicy="no-referrer" /> : <div class="now-playing-art music-art" />}
        <div class="now-playing-text">
          {t.live && <span class="music-live">LIVE</span>}
          <h2>{t.title}</h2>
          {artist && onOpen ? <button type="button" class="link" onClick={() => onOpen(artist)}>{t.artist} ›</button>
            : <p class="muted">{t.live && t.stream?.host ? <AuthorName pubkey={t.stream.host} /> : t.video && t.author ? <AuthorName pubkey={t.author} /> : t.artist}</p>}
          {album && onOpen && t.albumTitle && <button type="button" class="link small muted" onClick={() => onOpen(album)}>{t.albumTitle} ›</button>}
          {s.error && <p class="error small" role="alert">{s.error}</p>}
        </div>
        {!t.live && (
          <div class="music-seek">
            <span class="muted small">{wl.clock(s.time)}</span>
            <input type="range" min="0" max={total || 0} step="1" value={Math.min(s.time, total || 0)} disabled={!total}
              onInput={e => seek(Number(e.currentTarget.value))} aria-label="Seek" />
            <span class="muted small">{total ? wl.clock(total) : "--:--"}</span>
          </div>
        )}
        <div class="music-controls now-playing-controls">
          {song && <button type="button" class={`icon ${s.shuffled ? "on" : ""}`} onClick={() => toggleShuffle()} aria-pressed={s.shuffled} aria-label="Shuffle" title="Shuffle"><Glyph d={SHUFFLE} /></button>}
          {song && <button type="button" class="icon" onClick={previous} aria-label="Previous">⏮</button>}
          <button type="button" class="icon play big" onClick={toggle} aria-label={s.playing ? "Pause" : "Play"}>{s.playing ? "⏸" : "▶"}</button>
          {talk && allowsSpeed(t) && <button type="button" class={`small speed ${s.rate !== 1 ? "on" : ""}`} onClick={cycleSpeed} aria-label={`Speed ${speedLabel(s.rate)}`}>{speedLabel(s.rate)}</button>}
          {talk && <button type="button" class="icon" onClick={() => skip(-SKIP_BACK)} aria-label={`Back ${SKIP_BACK} seconds`}>↺{SKIP_BACK}</button>}
          {song && <button type="button" class="icon" onClick={next} aria-label="Next" disabled={!hasNext(s)}>⏭</button>}
          {talk && <button type="button" class="icon" onClick={() => skip(SKIP_FORWARD)} aria-label={`Forward ${SKIP_FORWARD} seconds`}>{SKIP_FORWARD}↻</button>}
          {song && <button type="button" class={`icon ${s.repeat !== "off" ? "on" : ""}`} onClick={cycleRepeat} aria-label={REPEAT_LABEL[s.repeat]} title={REPEAT_LABEL[s.repeat]}><Glyph d={REPEAT} one={s.repeat === "one"} /></button>}
        </div>
        <div class="now-playing-actions">
          {t.video
            ? <><button type="button" class="small" onClick={() => { onClose(); backToVideo(s) }}>Back to the video</button>
                <button type="button" class="small" onClick={stop}>Stop</button></>
            : t.live
            ? <>{onOpenLive && <button type="button" class="small" onClick={() => onOpenLive(t.stream)}>Back to the stream</button>}
                <button type="button" class="small" onClick={stop}>Stop</button></>
            : <><PlayInRoom track={t} label />
                <button type="button" class={`small ${queue ? "on" : ""}`} onClick={() => setQueue(!queue)} aria-pressed={queue}><Glyph d={QUEUE} size={16} /> Up Next</button>
                <ArtistZap track={t} />
                {/* A Nostr song: pay its author and name the song's address (Audio plan B8). */}
                {zapped.source?.kind === "nostrTrack" && playerTarget(zapped) && (zapped.splits?.length
                  ? <SongZapSplit key={about(zapped)} splits={zapped.splits} address={zapped.source.id} artist={zapped.artist}
                      title={about(zapped) !== about(t) ? zapped.title : ""} onOpen={on => setSplitOf(on ? zapped : null)} />
                  : <AudioZap key={about(zapped)} pubkey={playerTarget(zapped).author} target={playerTarget(zapped)} explain name={zapped.artist} />)}
                {t.source?.kind === "nostrTrack" && <SongShareMenu address={t.source.id} title={t.title} artist={t.artist} onPost={onClose} up label />}
                {playerTarget(t) && <button type="button" class={`small ${comments ? "on" : ""}`} onClick={() => setComments(comments ? null : t)} aria-pressed={!!comments}>Comments</button>}</>}
        </div>
        {queue && song && <UpNext state={s} />}
        {/* Comments and likes on a Nostr song or an episode (Audio plan B7). */}
        {comments && <AudioComments target={playerTarget(comments)} title={about(comments) !== about(t) ? comments.title : ""} onClose={() => setComments(null)} />}
      </div>
    </div>
  )
}
