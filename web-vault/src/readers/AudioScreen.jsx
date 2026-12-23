// The Audio feed (Audio plan B1; iPhone AudioBrowserView, Android AudioBrowserScreen): Music and Podcasts tabs over
// one shared player. The Music tab is the Wavlake browser exactly as it was; Podcasts is the web podcast step (B6),
// whose RSS reads need the feed's host to allow browsers (plan §8, no proxy).
import { useEffect, useState } from "preact/hooks"
import { MusicScreen } from "./MusicScreen.jsx"
import { AUDIO_TABS, onReveal, saveAudioTab, savedAudioTab } from "./audio-tabs.js"
import { PodcastsTab } from "./podcasts/PodcastsTab.jsx"

export function AudioScreen({ ctx }) {
  const [tab, setTab] = useState(savedAudioTab)
  useEffect(() => onReveal(() => setTab("podcasts")), [])
  const pick = t => { setTab(t); saveAudioTab(t) }
  return (
    <div class="audio-feed">
      <div class="reader-scope-row audio-tabs" role="tablist" aria-label="Audio">
        {AUDIO_TABS.map(t => (
          <button key={t.id} type="button" role="tab" aria-selected={tab === t.id} class={tab === t.id ? "on" : ""} onClick={() => pick(t.id)}>{t.label}</button>
        ))}
      </div>
      {tab === "music" ? <MusicScreen ctx={ctx} /> : <PodcastsTab ctx={ctx} />}
    </div>
  )
}
