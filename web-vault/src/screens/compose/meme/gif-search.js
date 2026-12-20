// nostr.build's GIF search (https://gifs.nostr.build/developers), the web twin of the iPhone's NostrBuildGifService.
// A browser identifies by its Origin (no key in the page); a site whose origin isn't registered gets 403
// client_not_registered, which the picker says plainly instead of showing an empty grid. Every media URL must be on
// https://gifs.nostr.build (the guide's rule), so anything else is dropped.

export const GIF_API = "https://gifs.nostr.build/api/v1/"
export const PAGE = 24
const HOST = "gifs.nostr.build"

export class GifSearchError extends Error {
  constructor(code) {
    super(code === 403 ? "nostr.build GIFs aren't switched on for this site yet." : code === 429 ? "nostr.build is busy. Try again in a moment."
      : `nostr.build GIFs are unavailable (${code}).`)
    this.code = code
  }
}

const onHost = u => { try { const x = new URL(u); return x.protocol === "https:" && x.hostname === HOST && !x.hash ? x.href : "" } catch { return "" } }

/** One page of the API's `items` -> [{ id, url, title, width, height, format, bytes, still, preview, aspect }]. */
export function decodeGifs(body) {
  return (Array.isArray(body?.items) ? body.items : []).flatMap(it => {
    const url = onHost(it?.url), p = it?.previews?.w240 ?? it?.previews?.medium
    const still = onHost(p?.still)
    if (!url || !still || !(it.width > 0 && it.height > 0)) return []
    return [{ id: String(it.id), url, title: String(it.title ?? ""), width: it.width, height: it.height,
      format: it.format === "webp" ? "webp" : "gif", bytes: Number.isFinite(it.bytes) ? it.bytes : null,
      still, preview: onHost(p?.animated) || still, aspect: Math.min(2.5, Math.max(0.5, it.width / it.height)) }]
  })
}

/** `query`, page `page` (0-based). `meme`: only GIFs small enough to write on in the page (5 MB). */
export async function searchGifs(query, { page = 0, meme = false, signal, fetchImpl = fetch } = {}) {
  const q = new URLSearchParams({ q: query, limit: String(PAGE), offset: String(page * PAGE) })
  if (meme) q.set("max_bytes", "5242880")
  const r = await fetchImpl(`${GIF_API}search?${q}`, { signal, credentials: "omit" })
  if (!r.ok) throw new GifSearchError(r.status)
  return decodeGifs(await r.json())
}

/** A picked GIF as a draft attachment that is already up: its link and imeta facts, nothing to upload (guide §9). */
export const gifAttachment = (g, id) => ({
  id, status: "done", url: g.url, preview: g.still, fromGifSearch: true, mime: g.format === "webp" ? "image/webp" : "image/gif",
  width: g.width, height: g.height, ...(g.bytes > 0 ? { size: g.bytes } : {}), ...(g.title ? { alt: g.title } : {}),
})
