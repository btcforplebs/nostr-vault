// The Podcasts page's Show and Sort choices (Podcasts page plan 2026-12-01; iPhone PodcastsTabState, Android
// PodcastsTabState.kt). Remembered across visits; anything unknown falls back to the default (All, Most shared).
export const PODCAST_SHOWS = [
  { id: "all", label: "All" },
  { id: "mine", label: "My shows" },
  { id: "follows", label: "Follows" },
  { id: "hop2", label: "Hop 2" },
]
export const PODCAST_SORTS = [
  { id: "shared", label: "Most shared" },
  { id: "recent", label: "Recently shared" },
  { id: "newest", label: "Newest episode" },
]
export const DEFAULT_VIEW = Object.freeze({ show: "all", sort: "shared" })
const KEY = "nv-podcasts-view"

export const isDefaultView = v => v.show === DEFAULT_VIEW.show && v.sort === DEFAULT_VIEW.sort

export function savedPodcastView(storage = globalThis.localStorage) {
  let raw = null
  try { raw = JSON.parse(storage?.getItem(KEY) ?? "null") } catch {}
  return {
    show: PODCAST_SHOWS.some(s => s.id === raw?.show) ? raw.show : DEFAULT_VIEW.show,
    sort: PODCAST_SORTS.some(s => s.id === raw?.sort) ? raw.sort : DEFAULT_VIEW.sort,
  }
}

export function savePodcastView(view, storage = globalThis.localStorage) {
  try { storage?.setItem(KEY, JSON.stringify({ show: view.show, sort: view.sort })) } catch {}
}
