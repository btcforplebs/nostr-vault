// The Audio feed's Podcasts tab (Audio plan B6), laid out like Music (NV_PODCASTS_MUSIC_STYLE_2026_12_01.md; iPhone
// PodcastsTabView, Android PodcastsTabScreen.kt): a search over your shows and shows people share, then the shelves
// Shared by your follows, Podcasters to follow, New shows to try, New episodes and Your shows. No filter menu: the
// shelves are the order (Logen 2026-12-01). "Share my shows" lives in Settings › Privacy. Show and episode pages open
// in place. Episodes play in the app's one player (B2: speed, back 15 / forward 30, resume).
import { useEffect, useState } from "preact/hooks"
import { onReveal, takeReveal } from "../audio-tabs.js"
import { PlayerBar } from "../PlayerBar.jsx"
import { PodcastAddFeed } from "./PodcastAddFeed.jsx"
import { PodcastEpisodePage } from "./PodcastEpisodePage.jsx"
import { PodcastDiscoverySections } from "./PodcastFollowsSection.jsx"
import { PodcastMyShows } from "./PodcastMyShows.jsx"
import { PodcastNewEpisodes } from "./PodcastNewEpisodes.jsx"
import { PodcastShowPage } from "./PodcastShowPage.jsx"
import { episodeFromNostr } from "./podcast-episode-ref.js"
import { followsNostrEpisodes, matchesQuery, newestEpisodes } from "./podcasts-page-model.js"
import { usePodcastDiscovery } from "./usePodcastDiscovery.js"
import { usePodcastSubscriptions } from "./usePodcastSubscriptions.js"

if (import.meta.env) import("./podcasts.css")

export function PodcastsTab({ ctx }) {
  const [query, setQuery] = useState("")
  const [allNew, setAllNew] = useState(false)
  const [path, setPath] = useState(() => takeReveal() ?? []) // [{ type: "show", show } | { type: "episode", episode } | { type: "add" }]
  // A boost post's Play, while this tab is already up.
  useEffect(() => { const f = () => { const p = takeReveal(); if (p) setPath(p) }; f(); return onReveal(f) }, [])
  const subs = usePodcastSubscriptions(ctx)
  const discovery = usePodcastDiscovery(ctx)
  const readOnly = !!ctx?.signer?.readOnly
  const push = p => { setPath(list => [...list, p]); globalThis.scrollTo?.(0, 0) }
  const back = () => setPath(list => list.slice(0, -1))
  const openShow = show => push({ type: "show", show })
  const openEpisode = episode => push({ type: "episode", episode })
  const openAdd = () => push({ type: "add" })
  const page = path[path.length - 1]

  const searching = !!query.trim()
  const mine = subs.rows.filter(r => matchesQuery(query, [r.title, r.author, r.host]))
  // Your shows' feeds plus your follows' Nostr shows (already in the discovery result: nothing more is fetched).
  const fromFollows = followsNostrEpisodes(discovery.result?.shows).map(({ ep, show }) => episodeFromNostr(ep, show)).filter(Boolean)
  const episodes = newestEpisodes([...subs.rows.flatMap(r => r.episodes), ...fromFollows]).filter(e => matchesQuery(query, [e.title, e.showTitle]))
  return (
    <div class="reader-feed music audio-podcasts">
      {page?.type === "show" ? <PodcastShowPage key={JSON.stringify(page.show)} ctx={ctx} show={page.show} onBack={back} onOpenEpisode={openEpisode} />
        : page?.type === "episode" ? <PodcastEpisodePage episode={page.episode} onBack={back} onOpenShow={openShow} />
        : page?.type === "add" ? <>
          <div class="reader-bar"><button type="button" class="link" onClick={back}>‹ Back</button></div>
          <PodcastAddFeed onOpenShow={openShow} />
        </>
        : <>
          <div class="music-top">
            <input type="search" class="music-search" value={query} onInput={e => setQuery(e.currentTarget.value)} placeholder="Search your shows and shows people share"
              aria-label="Search your shows and shows people share" enterkeyhint="search" autocapitalize="off" autocorrect="off" spellcheck={false} />
          </div>
          <PodcastDiscoverySections ctx={ctx} discovery={discovery} query={query} onOpenShow={openShow} onOpenEpisode={openEpisode}
            myFeeds={subs.rows.filter(r => r.ref.type === "feed").map(r => r.ref.url)} />
          <PodcastNewEpisodes episodes={episodes} open={allNew} searching={searching} onToggle={() => setAllNew(!allNew)} onOpenEpisode={openEpisode} />
          <PodcastMyShows s={subs.s} rows={mine} searching={searching} readOnly={readOnly} onOpenShow={openShow} onAdd={openAdd} />
        </>}
      <PlayerBar onOpen={() => {}} />
    </div>
  )
}
