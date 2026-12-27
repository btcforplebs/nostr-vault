// A song, episode or show being written, kept while the app is open: leaving the form (Back, "Edit show", a tab) and
// coming back finds it as it was, the finished uploads too. In memory only; it's let go once it's published.
import { useEffect, useState } from "preact/hooks"
import { newGuid } from "../../net/audio-publish.js"

const kept = new Map() // "<pubkey>:<form>" -> { [name]: value }

/** What `key`'s form kept under `name`, or undefined. */
export const keptOf = (key, name) => kept.get(key)?.[name]
export const keep = (key, name, value) => kept.set(key, { ...kept.get(key), [name]: value })
/** Published: the next one starts empty. */
export const forgetForm = key => kept.delete(key)

/** Who the form's post is: { id (a song's d, an episode's guid), at }, the same on every try with this audio file, so a
 *  try after one that may have arrived is the same song or episode, edited or not, and never a second one. */
export function sameEachTry(key, audio) {
  const file = audio?.sha256 ?? null, had = keptOf(key, "post")
  if (had && had.file === file) return had
  const post = { file, id: newGuid(), at: Math.floor(Date.now() / 1000) }
  keep(key, "post", post)
  return post
}

/** useState whose value is still there when the form is opened again. */
export function useKept(key, name, empty) {
  const [value, set] = useState(() => keptOf(key, name) ?? empty)
  useEffect(() => { if (value !== empty) keep(key, name, value); else if (kept.has(key)) keep(key, name, undefined) }, [value])
  return [value, set]
}
