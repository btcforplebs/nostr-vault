// NIP-30 custom emoji drawn as pictures (net/custom-emoji.js): in a note's text, a name, a reaction.
import { useEffect, useRef, useState } from "preact/hooks"
import { keepPicture, splitShortcodes, seenEmoji, onSeenEmoji } from "../net/custom-emoji.js"
import { clean } from "../net/clean-mode.js"

/** One emoji picture, sized to the text around it. */
export const EmojiImg = ({ code, url }) =>
  <img class="custom-emoji" src={url} alt={`:${code}:`} title={`:${code}:`} loading="lazy" referrerpolicy="no-referrer" draggable={false} onLoad={e => keepPicture(url, e.currentTarget)} />

/** `text` with each :shortcode: `map` has a picture for drawn as that picture. -> a string, or an array of nodes. */
export function emojiNodes(text, map, key = "e") {
  // Clean mode masks the words between pictures (net/clean-mode.js), never a shortcode.
  const parts = splitShortcodes(text, map)
  if (parts.length === 1) return clean(parts[0])
  return parts.map((s, i) => i % 2 === 0 ? clean(s) : <EmojiImg key={`${key}:${i}`} code={s} url={map.get(s)} />)
}

/** An emoji painted from a picture this page already has: a canvas has no address, so nothing is asked for. */
function HeldEmoji({ code, img }) {
  const ref = useRef(null), w = img.naturalWidth || 64, h = img.naturalHeight || 64, k = Math.min(1, 96 / h)
  useEffect(() => { const c = ref.current; try { c?.getContext?.("2d")?.drawImage(img, 0, 0, c.width, c.height) } catch {} }, [img])
  return <canvas ref={ref} class="custom-emoji" width={Math.max(1, Math.min(300, Math.round(w * k)))} height={Math.max(1, Math.round(h * k))} role="img" aria-label={`:${code}:`} title={`:${code}:`} />
}

/** emojiNodes for a message: `held` is net/message-emoji.js heldEmoji's, shared by the whole message. */
export function heldEmojiNodes(text, held, key) {
  if (!held?.left || !text.includes(":")) return clean(text)
  const out = []
  let last = 0
  for (const m of text.matchAll(/:([A-Za-z0-9_-]+):/g)) {
    const img = held.map.get(m[1])
    if (!img) continue
    if (held.left-- <= 0) { held.left = 0; break }
    if (m.index > last) out.push(clean(text.slice(last, m.index)))
    out.push(<HeldEmoji key={`${key}:${m.index}`} code={m[1]} img={img} />)
    last = m.index + m[0].length
  }
  if (!out.length) return clean(text)
  if (last < text.length) out.push(clean(text.slice(last)))
  return out
}

/** Re-renders when a reaction brings a new emoji picture. -> Map shortcode -> url */
export function useSeenEmoji() {
  const [, setTick] = useState(0)
  useEffect(() => onSeenEmoji(() => setTick(t => t + 1)), [])
  return seenEmoji()
}

/** A name (or any short text) with its custom emoji drawn; `map` from the profile's kind 0 emoji tags. */
export const EmojiText = ({ text, map }) => <>{emojiNodes(text, map)}</>

/** A reaction's emoji, or a summary of several ("🔥:blob:"): a :shortcode: with a known picture is drawn, unless
 *  `load` is false (a stranger's row: the picture would tell their server you looked), then it stays text. */
export function ReactionText({ text, load = true }) {
  const seen = useSeenEmoji()
  return <>{load ? emojiNodes(text, seen, "r") : text}</>
}
