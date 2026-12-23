// A message in words, for the places with one line for it (moved from group-photo.js, unchanged).
import { mediaType } from "./media.js"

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

