// A message in words, for the places with one line for it: the Messages list, a quoted reply, a notification. Links say
// what they are ("Article", "Post", "Photo", @Name) and never show their code. Nothing is fetched for a name: only one
// already in memory shows (profiles.js getProfile).
import { mediaType } from "./media.js"
import { parseFileLink } from "./dm-file.js"
import { getProfile } from "./profiles.js"
import { MESSAGE_TOKEN, messageRef, refLabel } from "./message-refs.js"
import { postGroupLink } from "./group-link.js"

const MEDIA_LINE = /^\s*https?:\/\/\S+\.(?:jpe?g|png|gif|webp|avif|heic|mp4|mov|webm|m4v)(?:\?\S*)?\s*$/i
/** A message's media links at its end, one per line (as sendGroupMedia writes them), and the words before them. */
export function splitTrailingMedia(text) {
  const lines = String(text ?? "").split("\n")
  const media = []
  while (lines.length && MEDIA_LINE.test(lines.at(-1))) media.unshift(lines.pop().trim())
  return { words: lines.join("\n").trim(), media }
}

/** A group row's preview of a message: its words without the trailing photo and video links, or what they are
 *  ("Photo", "Video", "3 photos", "2 photos, 1 video") when that's all it is. */
export function groupPreviewText(text) {
  const t = String(text ?? "")
  const { words, media } = splitTrailingMedia(t)
  if (!media.length) return t
  if (words) return words
  const videos = media.filter(u => mediaType(u) === "video").length, photos = media.length - videos
  const part = (n, one) => (n === 1 ? `1 ${one}` : `${n} ${one}s`)
  if (!videos) return photos === 1 ? "Photo" : part(photos, "photo")
  if (!photos) return videos === 1 ? "Video" : part(videos, "video")
  return `${part(photos, "photo")}, ${part(videos, "video")}`
}

/** "Photo" | "Video" | "Audio" | "File": a locked file by the type its sender gave it. */
export function fileLabel(link) {
  const mime = parseFileLink(link)?.mime ?? ""
  if (/^image\//i.test(mime)) return "Photo"
  if (/^video\//i.test(mime)) return "Video"
  return /^audio\//i.test(mime) ? "Audio" : "File"
}

const MAX_NAME = 40
const known = pk => getProfile(pk)?.name
const atName = (pk, nameOf) => `@${[...String(nameOf(pk) || "someone").replace(/\s+/g, " ").trim()].slice(0, MAX_NAME).join("") || "someone"}`

/** What one link says in a line, or null to leave it as it is (a web page's address). */
function linkWords(s, nameOf) {
  if (/#nv-dm=/.test(s)) return fileLabel(s)
  const r = messageRef(s)
  if (r) return r.q.type === "profile" ? atName(r.q.pubkey, nameOf) : refLabel(r)
  if (/^@?nostr:/i.test(s)) return "Nostr link"
  if (/^blossom:/i.test(s)) return { image: "Photo", video: "Video" }[mediaType(s.replace(/\?.*$/, ""))] ?? "File"
  if (/^htree:/i.test(s)) return "File"
  return postGroupLink(s) ? "Group" : null
}

/** A message as one line of words: runs of space are one space, trailing photo and video links go (or say what they
 *  are), and so does the code of the message a reply from another app starts with. "" only for an empty message.
 *  `nameOf(pubkey)`: a name already known, or nothing. */
export function messageLine(content, { nameOf = known } = {}) {
  const text = groupPreviewText(String(content ?? "").trim().replace(/^nostr:(?:note|nevent)1[a-z0-9]+[ \t]*\n\s*(?=\S)/i, ""))
  const parts = text.split(MESSAGE_TOKEN)
  for (let i = 1; i < parts.length; i += 2) {
    const url = parts[i].replace(/[.,;:!?]+$/, "")
    const words = linkWords(url, nameOf)
    if (words !== null) parts[i] = words + parts[i].slice(url.length)
  }
  return parts.join("").replace(/\s+/g, " ").trim()
}
