// Rows the Podcasts tab shares (Audio plan B6; iPhone PodcastRows, Android PodcastRows.kt): a show row and an episode
// list whose rows play in the one player or open the episode page.
import { useEffect, useState } from "preact/hooks"
import { current, onPlayer, playList, playerState, toggle } from "../player.js"
import { durationLabel, episodeItem } from "./podcast-episode-ref.js"

const dateLabel = s => (s ? new Date(s * 1000).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" }) : "")

/** A show or episode cover; one that's missing or doesn't load is the empty tile, not a broken-image icon. */
export function Cover({ src, small = false }) {
  const [failed, setFailed] = useState(false)
  useEffect(() => setFailed(false), [src])
  if (!src || failed) return <div class={small ? "music-art small" : "music-art"} />
  return <img src={src} alt="" loading="lazy" referrerpolicy="no-referrer" onError={() => setFailed(true)} />
}

export function ShowRow({ title, subtitle, art, badge, onOpen }) {
  return (
    <li>
      <button type="button" class="music-track podcast-show-row" onClick={onOpen}>
        <span class="music-cover"><Cover src={art} small /></span>
        <span class="music-track-text"><span class="music-track-title">{title}</span>{subtitle && <span class="muted small">{subtitle}</span>}</span>
        {badge && <span class="podcast-badge small">{badge}</span>}
      </button>
    </li>
  )
}

/** Episodes newest first: the title opens the episode page, the play button plays from here down the list. */
export function EpisodeList({ episodes, onOpen, showTitles = false }) {
  const [s, setS] = useState(playerState)
  useEffect(() => onPlayer(setS), [])
  const now = current(s)
  const items = episodes.map(episodeItem)
  return (
    <ol class="music-tracks podcast-episodes">
      {episodes.map((ep, i) => {
        const on = now?.id === items[i].id
        const meta = [showTitles && ep.showTitle, dateLabel(ep.published), durationLabel(ep.duration)].filter(Boolean).join(" · ")
        return (
          <li key={ep.playKey} class={on ? "on" : ""}>
            <div class="podcast-episode-row">
              <button type="button" class="music-track" onClick={() => onOpen(ep)} aria-label={`Open the episode ${ep.title}`}>
                <span class="music-track-text"><span class="music-track-title">{ep.title}</span>{meta && <span class="muted small">{meta}</span>}</span>
              </button>
              <button type="button" class="icon podcast-play" onClick={() => (on ? toggle() : playList(items, i))} aria-label={on && s.playing ? "Pause" : "Play"}>
                {on && s.playing ? "▮▮" : "▶"}
              </button>
            </div>
          </li>
        )
      })}
    </ol>
  )
}
