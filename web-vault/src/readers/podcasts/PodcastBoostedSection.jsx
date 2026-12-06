// "Boosted by people you follow" (NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md §4a; iPhone PodcastBoostedSection,
// Android shelf in PodcastsHomePage.kt): the episodes and shows your follows boosted in the last 30 days, most boosters
// first. Read-only: no boost button here; the episode page keeps its own. Each tile says "Boosted by Henrik" or
// "Boosted by Henrik + 2". A boost the page can't resolve to a feed it knows shows the booster's face and words, and
// opens the boost's own link only when tapped. Hidden when empty; the page's search filters it.
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "../../components/Avatar.jsx"
import { Row } from "../MusicScreen.jsx"
import { ShowRow } from "./PodcastRows.jsx"
import { boostTile, feedsByGuid, nostrEpisodesByGuid } from "./podcast-boost-tiles.js"
import { boostedLine } from "./podcast-boosts.js"
import { loadShow, onShows, showState } from "./podcast-feed-loader.js"
import { CAPS, matchesQuery } from "./podcasts-page-model.js"

const TITLE = "Boosted by people you follow"
const stateOf = url => showState({ type: "feed", url })

export function PodcastBoostedSection({ boosted, shows, knownFeeds, query, nameOf, onOpenShow, onOpenEpisode }) {
  const [open, setOpen] = useState(false)
  const [, setTick] = useState(0)
  useEffect(() => onShows(() => setTick(t => t + 1)), [])
  const searching = !!query.trim()
  const feeds = feedsByGuid(knownFeeds, stateOf)
  const nostrEpisodes = nostrEpisodesByGuid(shows)
  const tiles = (boosted ?? []).map(row => boostTile(row, { feeds, nostrEpisodes, stateOf }))
    .filter(t => matchesQuery(query, [t.title, ...t.row.messages.map(m => m.text), ...t.row.boosters.map(nameOf)]))
  const shown = open || searching ? tiles : tiles.slice(0, CAPS.shelf)
  // Feeds behind the tiles on screen, loaded so the boosted item can be found in them.
  const toLoad = shown.filter(t => t.ref?.type === "feed" && !t.episode && !stateOf(t.ref.url)).map(t => t.ref.url)
  useEffect(() => { for (const url of toLoad) loadShow({ type: "feed", url }) }, [toLoad.join(",")])
  if (!tiles.length) return null

  const go = t => () => {
    if (t.episode) onOpenEpisode(t.episode)
    else if (t.ref) onOpenShow(t.ref)
    else if (t.link) globalThis.open?.(t.link, "_blank", "noopener,noreferrer")
  }
  const sub = t => boostedLine(t.row.boosters, nameOf)
  return (
    <section class="podcast-section podcast-boosted" aria-label={TITLE}>
      <h3 class="music-head music-head-row">{TITLE}
        {tiles.length > CAPS.shelf && !searching && (
          <button type="button" class="link small" aria-expanded={open} onClick={() => setOpen(!open)}>{open ? "Show less" : `Show all ${tiles.length}`}</button>
        )}
      </h3>
      {open ? <ol class="music-tracks">{shown.map(t => (
        <ShowRow key={t.key} title={t.title} art={t.art} onOpen={go(t)} subtitle={sub(t)} />
      ))}</ol>
        : <Row items={shown.map(t => ({
          key: t.key, art: t.art, title: t.title, sub: sub(t), open: go(t),
          face: !t.art && !t.ref ? <Avatar pubkey={t.row.boosters[0]} size={120} /> : null,
        }))} />}
    </section>
  )
}
