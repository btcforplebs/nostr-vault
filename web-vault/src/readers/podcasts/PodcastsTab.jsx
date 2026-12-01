// The Audio feed's Podcasts tab (Audio plan B6, one page of sections by the Podcasts page plan 2026-12-01; iPhone
// PodcastsTabView, Android PodcastsTabScreen.kt): a search over your shows and shows people share, then My shows, New
// episodes, From your follows, Hop 2 and Mentioned, and a filter button (Show, Sort, Add RSS link…, Share my shows) at
// the right end of the search row, since the web has no toolbar slot. Show and episode pages open in place. Episodes
// play in the app's one player (B2: speed, back 15 / forward 30, resume).
import { useState } from "preact/hooks"
import { PlayerBar } from "../PlayerBar.jsx"
import { PodcastAddFeed } from "./PodcastAddFeed.jsx"
import { PodcastEpisodePage } from "./PodcastEpisodePage.jsx"
import { PodcastDiscoverySections } from "./PodcastFollowsSection.jsx"
import { PodcastMyShows } from "./PodcastMyShows.jsx"
import { PodcastNewEpisodes } from "./PodcastNewEpisodes.jsx"
import { PodcastShowPage } from "./PodcastShowPage.jsx"
import { PodcastsFilterMenu } from "./PodcastsFilterMenu.jsx"
import { matchesQuery, newestEpisodes, sectionsFor, sortRows } from "./podcasts-page-model.js"
import { savePodcastView, savedPodcastView } from "./podcasts-tab-state.js"
import { usePodcastSubscriptions } from "./usePodcastSubscriptions.js"

if (import.meta.env) import("./podcasts.css")

export function PodcastsTab({ ctx }) {
  const [view, setView] = useState(savedPodcastView)
  const [query, setQuery] = useState("")
  const [allNew, setAllNew] = useState(false)
  const [path, setPath] = useState([]) // [{ type: "show", show } | { type: "episode", episode } | { type: "add" }]
  const subs = usePodcastSubscriptions(ctx)
  const readOnly = !!ctx?.signer?.readOnly
  const pickView = v => { setView(v); savePodcastView(v) }
  const push = p => { setPath(list => [...list, p]); globalThis.scrollTo?.(0, 0) }
  const back = () => setPath(list => list.slice(0, -1))
  const openShow = show => push({ type: "show", show })
  const openEpisode = episode => push({ type: "episode", episode })
  const openAdd = () => push({ type: "add" })
  const page = path[path.length - 1]

  const shown = sectionsFor(view.show)
  const newestOf = r => r.episodes[0]?.published ?? null
  const mine = sortRows(subs.rows.filter(r => matchesQuery(query, [r.title, r.author, r.host])), view.sort === "newest" ? "newest" : "shared", newestOf)
  const episodes = newestEpisodes(subs.rows.flatMap(r => r.episodes)).filter(e => matchesQuery(query, [e.title, e.showTitle]))
  return (
    <div class="reader-feed music audio-podcasts">
      {page?.type === "show" ? <PodcastShowPage key={JSON.stringify(page.show)} ctx={ctx} show={page.show} onBack={back} onOpenEpisode={openEpisode} />
        : page?.type === "episode" ? <PodcastEpisodePage episode={page.episode} onBack={back} onOpenShow={openShow} />
        : page?.type === "add" ? <>
          <div class="reader-bar"><button type="button" class="link" onClick={back}>‹ Back</button></div>
          <PodcastAddFeed onOpenShow={openShow} />
        </>
        : <>
          <div class="music-top podcast-top">
            <input type="search" class="music-search" value={query} onInput={e => setQuery(e.currentTarget.value)} placeholder="Search your shows and shows people share"
              aria-label="Search your shows and shows people share" enterkeyhint="search" autocapitalize="off" autocorrect="off" spellcheck={false} />
            <PodcastsFilterMenu ctx={ctx} view={view} onView={pickView} subs={subs.s} onAdd={openAdd} />
          </div>
          {shown.mine && <PodcastMyShows s={subs.s} rows={mine} searching={!!query.trim()} readOnly={readOnly} onOpenShow={openShow} onAdd={openAdd} />}
          {shown.newEpisodes && <PodcastNewEpisodes episodes={episodes} open={allNew} searching={!!query.trim()} onToggle={() => setAllNew(!allNew)} onOpenEpisode={openEpisode} />}
          <PodcastDiscoverySections ctx={ctx} shown={shown} query={query} sort={view.sort} onOpenShow={openShow} />
        </>}
      <PlayerBar onOpen={() => {}} />
    </div>
  )
}
