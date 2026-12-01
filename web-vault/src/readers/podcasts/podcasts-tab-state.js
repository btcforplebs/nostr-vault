// Which part of the Podcasts tab shows (Audio plan B6; iPhone PodcastsTabView sections, Android PodcastsTabState.kt).
// Remembered across visits; anything unknown opens From your follows.
export const PODCAST_SECTIONS = [
  { id: "follows", label: "Follows", title: "From your follows" },
  { id: "subscribed", label: "Subscribed", title: "Subscribed" },
  { id: "add", label: "Add link", title: "Add RSS link" },
]
const KEY = "nv-podcasts-section"

export function savedPodcastSection(storage = globalThis.localStorage) {
  let raw = null
  try { raw = storage?.getItem(KEY) } catch {}
  return PODCAST_SECTIONS.some(s => s.id === raw) ? raw : "follows"
}

export function savePodcastSection(id, storage = globalThis.localStorage) {
  try { storage?.setItem(KEY, id) } catch {}
}
