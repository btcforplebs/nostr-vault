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
