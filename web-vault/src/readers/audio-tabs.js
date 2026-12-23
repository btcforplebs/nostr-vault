// Which Audio tab shows (Audio plan B1; iPhone AudioTabState, Android AudioTabState.kt). Remembered across visits.
export const AUDIO_TABS = [{ id: "music", label: "Music" }, { id: "podcasts", label: "Podcasts" }]
const KEY = "nv-audio-tab"

/** The saved tab, or Music for anything else (nothing saved, an old value, no storage). */
export function savedAudioTab(storage = globalThis.localStorage) {
  let raw = null
  try { raw = storage?.getItem(KEY) } catch {}
  return AUDIO_TABS.some(t => t.id === raw) ? raw : "music"
}

export function saveAudioTab(tab, storage = globalThis.localStorage) {
  try { storage?.setItem(KEY, tab) } catch {}
}

// An episode opened from a boost post: the Audio feed on Podcasts, at its show's page and then its own, so Back lands
// on the show (iPhone BoostAudioReveal, Android PodcastsTabState.reveal).
export const AUDIO_FEED_HASH = "#/feed?feed=music"
let path = null
const waiting = new Set()
export const onReveal = f => { waiting.add(f); return () => waiting.delete(f) }
export function revealEpisode(episode, loc = globalThis.location) {
  saveAudioTab("podcasts")
  path = [{ type: "show", show: episode.show }, { type: "episode", episode }]
  for (const f of waiting) f()
  if (loc) loc.hash = AUDIO_FEED_HASH
}
/** The page to open on, once. */
export const takeReveal = () => { const p = path; path = null; return p }
