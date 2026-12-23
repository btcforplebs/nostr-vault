// A message in words, for the places with one line for it: the Messages list, a quoted reply, a notification. Links say
// what they are ("Article", "Post", "Photo", @Name) and never show their code. Nothing is fetched for a name: only one
// already in memory shows (profiles.js getProfile).
import { npubEncode } from "nostr-tools/nip19"
import { mediaType } from "./media.js"
import { parseFileLink } from "./dm-file.js"
import { getProfile } from "./profiles.js"
import { MESSAGE_TOKEN, messageRef, refLabel } from "./message-refs.js"
import { postGroupLink } from "./group-link.js"
import { cashuToken, invoiceOf } from "./message-money.js"
import { audioLink } from "./message-audio.js"

// In two steps, each a single pass over the line: as one pattern, a long line of "….jpg?.jpg?…" took far longer.
const MEDIA_EXT = /.\.(?:jpe?g|png|gif|webp|avif|heic|mp4|mov|webm|m4v)(?=\?|$)/i
const isMediaLine = line => { const s = line.trim(); return /^https?:\/\/\S+$/i.test(s) && MEDIA_EXT.test(s.slice(s.indexOf("://") + 3)) }
/** A message's media links at its end, one per line (as sendGroupMedia writes them), and the words before them. */
export function splitTrailingMedia(text) {
  const lines = String(text ?? "").split("\n")
  const media = []
  while (lines.length && isMediaLine(lines.at(-1))) media.unshift(lines.pop().trim())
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
/** "@Name" for a name already known, else the short npub the message itself shows (NoteText knownMention). */
function atName(pk, nameOf) {
  const name = [...String(nameOf(pk) || "").slice(0, MAX_NAME * 8).replace(/\s+/g, " ").trim()].slice(0, MAX_NAME).join("")
  return name ? `@${name}` : `${npubEncode(pk).slice(0, 12)}…`
}

/** What one link says in a line, or null to leave it as it is (a web page's address). */
export function linkWords(s, nameOf = known) {
  if (/#nv-dm=/i.test(s)) return fileLabel(s)
  const r = messageRef(s)
  if (r) return r.q.type === "profile" ? atName(r.q.pubkey, nameOf) : refLabel(r)
  if (/^@?nostr:/i.test(s)) return "Nostr link"
  if (cashuToken(s)) return "Cashu token"
  if (/^l/i.test(s)) return invoiceOf(s) ? "Lightning invoice" : null
  if (audioLink(s)) return "Audio"
  if (/^blossom:/i.test(s)) return { image: "Photo", video: "Video" }[mediaType(s.replace(/\?.*$/, ""))] ?? "File"
  if (/^htree:/i.test(s)) return "File"
  return postGroupLink(s) ? "Group" : null
}

// One line shows a few hundred characters at most, and a code can be up to 5,000: no more of a message is read than this.
const MAX_READ = 8000
/** The start of `s`, not cut inside a word. */
function firstPart(s) {
  if (s.length <= MAX_READ) return s
  const cut = s.slice(0, MAX_READ), at = Math.max(cut.lastIndexOf(" "), cut.lastIndexOf("\n"))
  return at > 0 ? cut.slice(0, at) : cut
}
function withoutEndMarks(s) {
  let n = s.length
  while (n && ".,;:!?".includes(s[n - 1])) n--
  return s.slice(0, n)
}

/** A message as Copy gives it: its own text, with each file in it by what it is ("Photo"). */
export function copyText(content) {
  const s = String(content ?? "")
  return /#nv-dm=/i.test(s) ? s.split(MESSAGE_TOKEN).map((p, i) => (i % 2 && /#nv-dm=/i.test(p) ? fileLabel(p) : p)).join("") : s
}

/** A message as one line of words: runs of space are one space, trailing photo and video links go (or say what they
 *  are), and so does the code of the message a reply from another app starts with. "" only for an empty message.
 *  `nameOf(pubkey)`: a name already known, or nothing. */
export function messageLine(content, { nameOf = known } = {}) {
  const text = groupPreviewText(firstPart(String(content ?? "").trim()).replace(/^nostr:(?:note|nevent)1[a-z0-9]+[ \t]*\n\s*(?=\S)/i, ""))
  const parts = text.split(MESSAGE_TOKEN)
  for (let i = 1; i < parts.length; i += 2) {
    const url = withoutEndMarks(parts[i])
    const words = linkWords(url, nameOf)
    if (words !== null) parts[i] = words + parts[i].slice(url.length)
  }
  return parts.join("").replace(/\s+/g, " ").trim()
}
