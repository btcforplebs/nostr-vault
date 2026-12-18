// One note image (NoteMedia, MediaLightbox): a plain <img> of its https link. A photo that didn't load shows a box with
// "Try again" instead of the broken-image icon (media engine), and the browser coming back online tries it again by
// itself. `author` is kept for the callers; the web has no mesh to read a photo from (the browser FIPS node was
// removed 2026-12-18), and a .fips link never reaches here (net/mesh-host.js).
import { useEffect, useState } from "preact/hooks"
import { onRetry, retry } from "../net/media-engine.js"
import { meshHost } from "../net/mesh-host.js"

// Vite only (the node tests have no CSS loader): the "didn't load" box, wherever a photo is drawn.
if (import.meta.env) import("../styles/media.css")

/** `item`: { url, x?, width?, height? } (noteMedia, imageItem). `onError`: the caller's, run when the image fails. */
export function MediaImage({ item, author, onError: broken, ...img }) {
  const [state, setState] = useState("web") // or "retry": it didn't load
  const [tries, setTries] = useState(0)
  const again = () => { retry(item.url); setTries(n => n + 1); setState("web") }
  useEffect(() => { setState("web") }, [item.url])
  useEffect(() => (state === "retry" ? onRetry(u => { if (u == null || u === item.url) again() }) : undefined), [state, item.url])

  const onError = e => {
    if (broken) return broken(e)
    if (/^https?:/i.test(item.url ?? "")) setState("retry")
  }

  if (meshHost(item.url)) return null // never looked up over DNS
  if (state === "retry") return <RetryBox item={item} onRetry={again} />
  return <img key={tries} src={item.url} alt="" referrerpolicy="no-referrer" onError={onError} {...img} />
}

export const RETRY_TEXT = "Photo didn't load"

/** A web photo that didn't load: its place, the words and Try again (the tap stays here, not on the note). */
export function RetryBox({ item, onRetry }) {
  return <span class="media-mesh failed" style={ratio(item)} role="status">
    <span class="media-mesh-text">{RETRY_TEXT}</span>
    <button type="button" class="media-retry" onClick={e => { e.stopPropagation(); e.preventDefault(); onRetry() }}>Try again</button>
  </span>
}

// Hold the photo's own shape while it loads, when the note says it.
const ratio = it => (it.width && it.height ? { aspectRatio: `${it.width} / ${it.height}` } : undefined)
