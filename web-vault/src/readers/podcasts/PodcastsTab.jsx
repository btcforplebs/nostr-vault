// The Audio feed's Podcasts tab (Audio plan B6; iPhone PodcastsTabView, Android PodcastsTabScreen.kt): shows from your
// follows, your subscriptions, and a pasted RSS link, with show and episode pages opened in place. Episodes play in
// the app's one player (B2: speed, back 15 / forward 30, resume).
import { useState } from "preact/hooks"
import { PlayerBar } from "../PlayerBar.jsx"
import { PodcastAddFeed } from "./PodcastAddFeed.jsx"
import { PodcastEpisodePage } from "./PodcastEpisodePage.jsx"
import { PodcastFollowsSection } from "./PodcastFollowsSection.jsx"
import { PodcastShowPage } from "./PodcastShowPage.jsx"
import { PodcastSubscribedSection } from "./PodcastSubscribedSection.jsx"
import { PODCAST_SECTIONS, savePodcastSection, savedPodcastSection } from "./podcasts-tab-state.js"

if (import.meta.env) import("./podcasts.css")

export function PodcastsTab({ ctx }) {
  const [section, setSection] = useState(savedPodcastSection)
  const [path, setPath] = useState([]) // [{ type: "show", show } | { type: "episode", episode }]
  const pick = id => { setSection(id); savePodcastSection(id) }
  const push = p => { setPath(list => [...list, p]); globalThis.scrollTo?.(0, 0) }
  const back = () => setPath(list => list.slice(0, -1))
  const openShow = show => push({ type: "show", show })
  const openEpisode = episode => push({ type: "episode", episode })
  const page = path[path.length - 1]
  return (
    <div class="reader-feed music audio-podcasts">
      {page?.type === "show" ? <PodcastShowPage key={JSON.stringify(page.show)} ctx={ctx} show={page.show} onBack={back} onOpenEpisode={openEpisode} />
        : page?.type === "episode" ? <PodcastEpisodePage episode={page.episode} onBack={back} onOpenShow={openShow} />
        : <>
          <div class="reader-scope-row podcast-sections" role="tablist" aria-label="Podcasts">
            {PODCAST_SECTIONS.map(s => (
              <button key={s.id} type="button" role="tab" aria-selected={section === s.id} class={section === s.id ? "on" : ""} onClick={() => pick(s.id)} title={s.title}>{s.label}</button>
            ))}
          </div>
          {section === "follows" ? <PodcastFollowsSection ctx={ctx} onOpenShow={openShow} />
            : section === "subscribed" ? <PodcastSubscribedSection ctx={ctx} onOpenShow={openShow} onAdd={() => pick("add")} />
            : <PodcastAddFeed onOpenShow={openShow} />}
        </>}
      <PlayerBar onOpen={() => {}} />
    </div>
  )
}
