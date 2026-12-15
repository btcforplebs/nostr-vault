// Reactions in a group voice room (Logen go e11876a8): each one shows on its sender's face, where the mute mark sits,
// popping in and fading each time they send one; no floating bubbles in rooms (livestreams keep ReactionOverlay.jsx).
// The rules (5 per 2 s per sender pubkey) are net/reaction-burst.js; the wire (a data message, nips#2583) is
// net/voice-reactions.js. Styles: styles/group-voice.css.
import { useEffect, useRef, useState } from "preact/hooks"
import { addFaceReaction, liveFaces, newBurst, nextFaceFade, quickBar, sendGate } from "../net/reaction-burst.js"
import { defaultReaction } from "../net/reaction-pref.js"
import { myEmoji } from "../net/custom-emoji.js"

/** One room's face reactions, reset when `key` changes. -> { faces: Map pubkey -> reaction, add(r), allow() } where
 *  allow() is the 300 ms send throttle. A timer runs only while a reaction is up. */
export function useFaceReactions(key) {
  const burst = useRef(null), gate = useRef(null)
  const [, redraw] = useState(0)
  const [wake, setWake] = useState(0)
  if (!burst.current || burst.current.key !== key) { burst.current = { key, b: newBurst() }; gate.current = sendGate() }
  const b = burst.current.b
  const now = Date.now()
  const fade = nextFaceFade(b, now)
  useEffect(() => {
    if (fade == null) return
    const t = setTimeout(() => setWake(w => w + 1), fade + 20)
    return () => clearTimeout(t)
  }, [fade == null ? null : Math.round(now + fade), wake])
  return {
    faces: liveFaces(b, now),
    add: r => { if (addFaceReaction(burst.current.b, r, Date.now())) redraw(n => n + 1) },
    allow: () => gate.current(Date.now()),
  }
}

/** The emoji on a face. Key it by the reaction (r.key) where it is drawn, so each new one pops in again. A custom emoji is its picture when
 *  `load` (the sender's own picture may load: voiceFaceShown), else ✨, so a stranger's picture host learns nothing.
 *  The wire carries only the picture's URL, so a custom one is labelled "custom emoji", never by its URL. */
export function FaceReaction({ r, load }) {
  return (
    <span class={`voice-face-reaction${r.mine ? " mine" : ""}`} role="img" aria-label={`reacted ${r.custom ? "custom emoji" : r.emoji}`} title={r.custom ? "custom emoji" : r.emoji}>
      {r.custom
        ? (load ? <img src={r.custom.url} alt="custom emoji" referrerpolicy="no-referrer" draggable={false} /> : "✨")
        : r.emoji}
    </span>
  )
}

/** The room's emoji bar: your default first, the quick five, then up to 8 of your own custom emoji (your emoji list).
 *  `onPick(emoji, custom?)`. */
export function RoomReactionBar({ ctx, onPick, label = "React in the voice room" }) {
  const [mine, setMine] = useState([])
  const me = ctx?.session?.pubkey
  useEffect(() => {
    let live = true
    if (me) myEmoji(ctx).then(l => live && setMine((l ?? []).slice(0, 8))).catch(() => {})
    return () => { live = false }
  }, [me])
  return (
    <div class="reaction-bar" role="group" aria-label={label}>
      {quickBar(defaultReaction()).map(e => <button key={e} type="button" class="reaction-pick" aria-label={`React ${e}`} onClick={() => onPick(e)}>{e}</button>)}
      {mine.map(x => (
        <button key={x.code} type="button" class="reaction-pick" aria-label={`React :${x.code}:`} title={`:${x.code}:`}
          onClick={() => onPick(`:${x.code}:`, { shortcode: x.code, url: x.url })}>
          <img class="custom-emoji" src={x.url} alt={`:${x.code}:`} referrerpolicy="no-referrer" draggable={false} />
        </button>
      ))}
    </div>
  )
}
