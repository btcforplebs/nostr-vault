// One episode's page (Audio plan B6; iPhone PodcastEpisodePage, Android PodcastEpisodePage.kt): art, title, play, the
// show notes, its web page, a zap for the podcaster (B8, AudioZap), and comments and likes (B7, AudioComments) when
// the episode has a guid to point at.
// Plays in the one player with speed, skip and resume (B2).
import { useEffect, useState } from "preact/hooks"
import { current, onPlayer, playList, playerState, toggle } from "../player.js"
import { meshHost } from "../../net/mesh-host.js"
import { AudioComments } from "../AudioComments.jsx"
import { AudioZap } from "../AudioZap.jsx"
import { podcastTarget } from "../audio-comments.js"
import { Cover } from "./PodcastRows.jsx"
import { durationLabel, episodeItem } from "./podcast-episode-ref.js"

export function PodcastEpisodePage({ episode, onBack, onOpenShow }) {
  const [s, setS] = useState(playerState)
  useEffect(() => onPlayer(setS), [])
  const item = episodeItem(episode)
  const on = current(s)?.id === item.id
  const when = episode.published ? new Date(episode.published * 1000).toLocaleDateString(undefined, { year: "numeric", month: "long", day: "numeric" }) : ""
  return (
    <div class="music-page podcast-page">
      <div class="reader-bar"><button type="button" class="link" onClick={onBack}>‹ Back</button></div>
      <div class="music-hero">
        <Cover src={episode.artUrl} />
        <div>
          <h2>{episode.title}</h2>
          <button type="button" class="link" onClick={() => onOpenShow(episode.show)}>{episode.showTitle}</button>
          <p class="muted small">{[when, durationLabel(episode.duration)].filter(Boolean).join(" · ")}</p>
        </div>
      </div>
      <div class="music-actions podcast-episode-actions">
        <button type="button" class="primary" onClick={() => (on ? toggle() : playList([item], 0))}>{on && s.playing ? "Pause" : "Play"}</button>
        {episode.podcaster && <AudioZap pubkey={episode.podcaster} target={episode.podcastId ? podcastTarget("episode", episode.podcastId.guid, episode.link) : null} linkedByFeed={episode.linkedByFeed} />}
        {episode.link && (meshHost(episode.link) ? <span class="muted small">{episode.link}</span> : <a class="small" href={episode.link} target="_blank" rel="noopener noreferrer">Episode page</a>)}
      </div>
      {episode.summary && <p class="podcast-summary">{episode.summary}</p>}
      {episode.podcastId && <div class="podcast-comments"><AudioComments target={podcastTarget("episode", episode.podcastId.guid, episode.link)} /></div>}
    </div>
  )
}
