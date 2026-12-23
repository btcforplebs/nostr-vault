// Custom emoji (NIP-30) in a message. The message is kept with the emoji tags its words use, and one is drawn as its
// picture only when it is one of your own emoji and this page already has that picture (custom-emoji.js keepPicture):
// asking for it would tell its server you opened the message. Any other stays as its :name:.
import { emojiMap, heldPicture } from "./custom-emoji.js"

const MAX_KEPT = 50
const MAX_URL = 1000

/** The emoji tags to keep with an opened message, or null for none. */
export function messageEmojiTags({ content, tags }) {
  if (!Array.isArray(tags) || !content.includes(":")) return null
  const used = new Set(Array.from(content.matchAll(/(?<=:)[A-Za-z0-9_-]+(?=:)/g), m => m[0])), out = []
  for (const [code, url] of emojiMap(tags)) if (out.length < MAX_KEPT && used.has(code) && url.length <= MAX_URL) out.push(["emoji", code, url])
  return out.length ? out : null
}

/** Pictures drawn in one message at most; the rest are their names. */
const MAX_PICTURES = 100

/** What a message's emoji are drawn from: { map: shortcode -> the picture this page has, left }, or null for none. */
export const heldEmoji = tags => (tags?.length ? heldPictures(emojiMap(tags), MAX_PICTURES) : null)
/** The same from a map of shortcode -> url: a person's name (profiles.js), with fewer. */
export function heldPictures(urls, left = 3) {
  const map = new Map()
  for (const [code, url] of urls ?? []) { const img = heldPicture(url); if (img) map.set(code, img) }
  return map.size ? { map, left } : null
}
