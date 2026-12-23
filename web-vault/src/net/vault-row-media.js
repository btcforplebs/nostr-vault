// What one "Vault" line shows of a note (VaultScreen ActivityRow), as the iPhone's VaultActivityRow will: its words
// with the links that get drawn taken out, its media as small thumbnails, and its first other web link as one card.
// - media: pictures (GIFs too: drawn as they are, so they move), video files and YouTube links, text first, then
//   imeta-only ones. A video is a still with a play mark, never a player: the tap opens the note (Logen 17792f64).
//   imeta says which of its urls are videos (`m video/*`), so an extensionless video is never drawn as an <img>.
// - link: the first web link that is not media and not a .fips name (a card would send that name to DNS).
// The rest of the text stays as written, with its whitespace folded to single spaces (previewOf).
import { mediaType } from "./media.js"
import { imetaMedia } from "./note-media.js"
import { meshHost } from "./mesh-host.js"
import { imetaPreview } from "../components/grid-thumb.js"
import { youTubeVideo, youTubeThumb } from "../components/oembed.js"

const URL_RE = /https?:\/\/[^\s<>"]+/gi
const ARTICLE_KIND = 30023
const CUT = "\u0000" // where a link left the text
const tagValue = (tags, name) => tags.find(t => t[0] === name && t[1])?.[1]

/** A link with the sentence punctuation after it left off, and any ")" without a "(" in the link: "pic.jpg," -> "pic.jpg",
 *  "(see https://x.com/a)." links to https://x.com/a. NoteText's links too. */
export function trimLink(s) {
  let end = s.length, extra = null // extra: how many more ")" than "(" what is left has, counted once
  for (; end > 0; end--) {
    const last = s[end - 1]
    if (last === ")") {
      extra ??= s.split(")").length - s.split("(").length
      if (extra-- <= 0) break
    } else if (!".,;:!?".includes(last)) break
  }
  return s.slice(0, end)
}

/** One link of a note as a row's media item, or null: { url, type: "image" | "video" | "youtube", poster? }.
 *  `poster`: a video's imeta `thumb` / `image`, a YouTube video's thumbnail. */
function mediaItem(url, meta, tags) {
  const yt = youTubeVideo(url)
  if (yt) return { url, type: "youtube", poster: youTubeThumb(yt.id) }
  // A .fips link stays text: an <img> or <video> of it would look the name up over DNS (net/mesh-host.js).
  if (meshHost(url)) return null
  const type = meta.get(url)?.type || mediaType(url)
  if (type === "image") return { url, type }
  if (type === "video") {
    const p = imetaPreview(url, tags), poster = p.thumb ?? p.image
    return poster ? { url, type, poster } : { url, type }
  }
  return null
}

/** A note -> { preview, media, link } for its Vault line. An article's preview is its title or summary (previewOf). */
export function rowLook(ev) {
  const text = String(ev?.content ?? ""), tags = ev?.tags ?? []
  const meta = imetaMedia(tags)
  const media = [], seen = new Set()
  let link = null
  const add = m => { if (!seen.has(m.url)) { seen.add(m.url); media.push(m) } }
  const words = text.replace(URL_RE, raw => {
    const url = trimLink(raw), rest = raw.slice(url.length)
    const m = mediaItem(url, meta, tags)
    if (m) { add(m); return CUT + rest }
    if (!link && !meshHost(url)) { link = url; return CUT + rest }
    if (url === link) return CUT + rest
    return raw
  })
  for (const m of meta.values()) { const it = mediaItem(m.url, meta, tags); if (it) add(it) }
  // A cut link's punctuation joins the word before it ("see pic.jpg, nice" -> "see, nice").
  let preview = words.replace(/\s*\u0000(?=[.,;:!?)])/g, "").replaceAll(CUT, " ").split(/\s+/).filter(Boolean).join(" ")
  if (ev?.kind === ARTICLE_KIND) preview = tagValue(tags, "title") || tagValue(tags, "summary") || preview
  return { preview, media, link }
}

/** The row fields that come from a note: its look, and `images` (its pictures' urls, for the readers that draw only
 *  pictures: the Vault napplet, the desktop widget). */
export function rowFields(ev) {
  const { preview, media, link } = rowLook(ev)
  return { preview, media, link, images: media.filter(m => m.type === "image").map(m => m.url) }
}
