// What a ~130 px grid tile draws (media perf review 2026-11-28, findings 1-2): a 12 MP original filled the first screen
// of Media with 48 photos, 28.9 MB. A note's imeta can name a small copy (NIP-92 with NIP-94's fields): `thumb`, a
// thumbnail with the same aspect ratio, and `image`, a preview the size of the file (for a video, its poster frame).
// A photo tile draws `thumb` when there is one and the original when there isn't or the thumb fails; a video tile draws
// `thumb`, else `image`, and never the video itself, so no video bytes are read until the note is opened.

import { meshHost } from "../net/fips-ref.js"

// A web link, as imeta urls are (net/note-media.js), but not a .fips one: a plain <img> would send its name (and npub)
// to DNS. Only the original goes through the mesh path (MediaImage), so a failed thumb falls back to it.
const web = u => typeof u === "string" && /^https?:\/\/\S+$/i.test(u) && !meshHost(u) ? u : undefined

/** One imeta tag's "key value" parts -> { key: value }; the first of each key wins (as net/note-media.js). */
function fields(tag) {
  const f = {}
  for (const part of tag.slice(1)) {
    const s = String(part), i = s.indexOf(" ")
    if (i > 0) f[s.slice(0, i)] ??= s.slice(i + 1).trim()
  }
  return f
}

/** The small copies the note's imeta names for `url`: { thumb?, image? }, web links only. */
export function imetaPreview(url, tags) {
  for (const t of tags ?? []) {
    if (t?.[0] !== "imeta") continue
    const f = fields(t)
    if (f.url !== url) continue
    const out = {}, thumb = web(f.thumb), image = web(f.image), size = Number(f.size)
    if (thumb && thumb !== url) out.thumb = thumb
    if (image && image !== url) out.image = image
    if (Number.isInteger(size) && size > 0) out.size = size
    return out
  }
  return {}
}

/** A photo tile's small copy: imeta `thumb` (`image` is full size, so it saves nothing for a photo), else the copy
 *  the photo's own host makes (hostSmall). Only 2 of 63 photos in a sample of 2,001 notes named a thumb (MEDIA-1). */
export function photoThumb(url, tags) {
  const p = imetaPreview(url, tags)
  return p.thumb ?? hostSmall(url, p.size)
}

// ---- Copies the photo's own host makes ----
// A browser can't ask for a smaller picture from a host that doesn't make one, and a third-party resizer would see
// every link (privacy.html), so only the photo's own host is asked (MEDIA-1, bug+perf board 12-05; measured 12-05):
// - image.nostr.build and i.nostr.build serve /resp/240p/<file>: 426 px wide, sharp in a ~130 px tile at 3x (684 KB
//   -> 70 KB). Their /thumb/ is 140-200 px, too soft.
// - <name>.blossom.band (nostr.build's Blossom) answers ?w=320 with a redirect to that same copy.
// Others (blossom.primal.net, nostr.download, other Blossom servers) ignore a size and send the original.
// A GIF is left alone: /resp/ sends the whole animation. A copy that fails falls back to the original (GridPhoto).

/** An original this small is drawn as it is: the host's copy can be larger than it (29 KB -> 47 KB, measured). */
export const HOST_SMALL_MIN_BYTES = 150_000
const NOSTR_BUILD = /^https:\/\/(image|i)\.nostr\.build\/([A-Za-z0-9_-]+\.(?:jpe?g|png|webp))$/i
const BLOSSOM_BAND = /^https:\/\/(?:[a-z0-9-]+\.)+blossom\.band\/[0-9a-f]{64}\.(?:jpe?g|png|webp)$/i

/** The host's own ~426 px copy of a photo `url`, or undefined. `size`: the original's bytes, when the note says. */
export function hostSmall(url, size) {
  if (typeof url !== "string" || (size > 0 && size < HOST_SMALL_MIN_BYTES)) return undefined
  const nb = NOSTR_BUILD.exec(url)
  if (nb) return `https://${nb[1].toLowerCase()}.nostr.build/resp/240p/${nb[2]}`
  if (BLOSSOM_BAND.test(url)) return `${url}?w=320`
  return undefined
}

/** A video tile's still: imeta `thumb`, else `image`; undefined = a plain tile with the play mark. */
export function videoPoster(url, tags) {
  const p = imetaPreview(url, tags)
  return p.thumb ?? p.image
}

/** Vault › Media "In your notes" rows ({ url, noteId, item }, net/vault-lists.js mediaFor) with what each tile draws,
 *  from the note it came from (`own`: your events): a photo's imeta `thumb`, a video's `poster` (the rows include
 *  imeta videos, and an <img> of one read the whole file: 10 MB for 6 clips). Other lists pass through as they are. */
export function withThumbs(mode, filter, items, own) {
  if (mode !== "media" || filter !== "notes" || !items.length) return items
  const tags = new Map(own.map(e => [e.id, e.tags]))
  return items.map(p => {
    const t = tags.get(p.noteId)
    if (p.item?.type === "video") { const poster = videoPoster(p.url, t); return poster ? { ...p, poster } : p }
    const thumb = photoThumb(p.url, t)
    return thumb ? { ...p, thumb } : p
  })
}
