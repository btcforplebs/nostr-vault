// A link as a card (LinkPreviewCard.swift). When the card scrolls near, this browser fetches the page's OpenGraph
// itself (link-preview.js) and, if the site allows it, shows its og:image, site name, title, description and domain.
// Most sites refuse a cross-site read (CORS), and then it stays the iPhone's fallback: a link glyph, the domain and an
// arrow out. Opens in a new tab and never opens the card around it.
import { useEffect, useRef, useState } from "preact/hooks"
import { cachedPreview, canPreview, linkPreviews, loadPreview } from "./link-preview.js"
import { clean } from "../net/clean-mode.js"
import { liteMedia } from "../net/lite-media.js"
import { meshHost } from "../net/mesh-host.js"
import { decorPlan } from "../net/media-policy.js" // Low data: no banner / link-card image

/** Whether the card asks the page for its preview: a public https page not yet read, and the note's author trusted. */
export const mayFetchPreview = (url, load) => !!load && linkPreviews() && cachedPreview(url) === undefined && canPreview(url)
/** The preview the card draws: none when `load` is off, even one read earlier for a trusted note's card. */
export const previewShown = (meta, load) => load && linkPreviews() ? meta : undefined

const domain = url => { try { return new URL(url).hostname.replace(/^www\./, "") } catch { return url } }

/** `load` false (a stranger's note in the Vault lists): the plain card only, nothing fetched, no cached og:image. */
export function LinkCard({ url, load = true }) {
  const ref = useRef(null)
  const [got, setMeta] = useState(() => cachedPreview(url))
  const meta = previewShown(got, load)
  const [badImage, setBadImage] = useState(false)
  useEffect(() => {
    setMeta(cachedPreview(url)); setBadImage(false)
    if (!mayFetchPreview(url, load)) return
    let live = true
    const ask = () => loadPreview(url).then(m => { if (live) setMeta(m) })
    if (!ref.current || !globalThis.IntersectionObserver) { ask(); return () => { live = false } }
    const io = new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) { io.disconnect(); ask() } }, { rootMargin: "300px" })
    io.observe(ref.current)
    return () => { live = false; io.disconnect() }
  }, [url, load])

  if (meshHost(url)) return <span ref={ref} class="link-card"><span class="link-card-domain">{url}</span></span> // text, never opened
  const stop = e => e.stopPropagation()
  if (meta?.title) {
    return (
      <a ref={ref} class={meta.video ? "link-card link-card-rich link-card-video" : "link-card link-card-rich"} href={url} target="_blank" rel="noopener noreferrer" onClick={stop} title={url} aria-label={meta.video ? `${meta.siteName ? `${meta.siteName} video` : "Video"}: ${meta.title}${meta.description ? `, by ${meta.description}` : ""}` : undefined}>
        {meta.image && !badImage && decorPlan({ lowData: liteMedia() }) !== "none" && <img class="link-card-image" src={meta.image} alt="" loading="lazy" referrerpolicy="no-referrer" onError={() => setBadImage(true)} />}
        <span class="link-card-text">
          {meta.siteName && <span class="link-card-site">{meta.siteName}</span>}
          <span class="link-card-title">{clean(meta.title)}</span>
          {meta.description && <span class="link-card-desc">{clean(meta.description)}</span>}
          <span class="link-card-host">{domain(url)}</span>
        </span>
      </a>
    )
  }
  return (
    <a ref={ref} class="link-card" href={url} target="_blank" rel="noopener noreferrer" onClick={stop} title={url}>
      <svg class="link-card-glyph" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true">
        <path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1" />
      </svg>
      <span class="link-card-domain">{domain(url)}</span>
      <svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 17 17 7M8 7h9v9" /></svg>
    </a>
  )
}
