// "New episodes" (Podcasts page plan 2026-12-01; iPhone PodcastNewEpisodesSection, Android
// PodcastNewEpisodesSection.kt): the latest episodes across your shows and your follows' Nostr shows, newest first,
// from the feeds Your shows already loads and the discovery result (no new reads). 5 shown, then "Show all".
import { EpisodeList } from "./PodcastRows.jsx"
import { CAPS, capped } from "./podcasts-page-model.js"
import { ShowAll } from "./ShowAll.jsx"

export function PodcastNewEpisodes({ episodes, open, searching, onToggle, onOpenEpisode }) {
  if (!episodes.length) return null
  const { shown, more } = capped(episodes, CAPS.newEpisodes, open || searching)
  return <>
    <h3 class="music-head">New episodes</h3>
    <EpisodeList episodes={shown} onOpen={onOpenEpisode} showTitles />
    <ShowAll more={more && !searching} open={open} onToggle={onToggle} />
  </>
}
