// The Audio feed (Audio plan B1; iPhone AudioBrowserView, Android AudioBrowserScreen): Music and Podcasts tabs over
// one shared player. The Music tab is the Wavlake browser exactly as it was; Podcasts is a placeholder until the web
// podcast step (its RSS reads need their own answer to CORS, plan §8).
import { useState } from "preact/hooks"
import { MusicScreen } from "./MusicScreen.jsx"
import { AUDIO_TABS, saveAudioTab, savedAudioTab } from "./audio-tabs.js"

export function AudioScreen({ ctx }) {
  const [tab, setTab] = useState(savedAudioTab)
  const pick = t => { setTab(t); saveAudioTab(t) }
  return (
    <div class="audio-feed">
      <div class="reader-scope-row audio-tabs" role="tablist" aria-label="Audio">
        {AUDIO_TABS.map(t => (
          <button key={t.id} type="button" role="tab" aria-selected={tab === t.id} class={tab === t.id ? "on" : ""} onClick={() => pick(t.id)}>{t.label}</button>
        ))}
      </div>
      {tab === "music" ? <MusicScreen ctx={ctx} /> : <AudioPodcastsPlaceholder />}
    </div>
  )
}

function AudioPodcastsPlaceholder() {
  return (
    <div class="reader-feed audio-podcasts">
      <p class="empty"><strong>Podcasts are coming soon</strong><br />Shows from people you follow will appear here.</p>
    </div>
  )
}
