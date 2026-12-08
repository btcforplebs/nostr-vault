// The reaction bubbles and the quick bar, the same on a voice room and a livestream (voice room plan §5c). Bubbles rise
// up the right edge of the room grid or the video and fade after 3 s; never in the chat column. The rules (dedupe,
// per-sender cap, grouping, 4 on screen, backlog cut) are net/reaction-burst.js. Styles: styles/group-voice.css.
import { useEffect, useRef, useState } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
import { addReaction, liveBubbles, newBurst, nextFade, quickBar, sendGate } from "../net/reaction-burst.js"
import { defaultReaction } from "../net/reaction-pref.js"

/** One burst for a room or stream on screen, reset when `key` changes. -> { bubbles, add(reaction), allow() } where
 *  allow() is the 300 ms send throttle. A timer runs only while a bubble is up. */
export function useReactionBurst(key) {
  const burst = useRef(null), gate = useRef(null)
  const [, redraw] = useState(0)
  const [wake, setWake] = useState(0)
  if (!burst.current || burst.current.key !== key) { burst.current = { key, b: newBurst() }; gate.current = sendGate() }
  const b = burst.current.b
  const now = Date.now()
  const fade = nextFade(b, now)
  useEffect(() => {
    if (fade == null) return
    const t = setTimeout(() => setWake(w => w + 1), fade + 20)
    return () => clearTimeout(t)
  }, [fade == null ? null : Math.round(now + fade), wake])
  return {
    bubbles: liveBubbles(b, now),
    add: r => { if (addReaction(burst.current.b, r, Date.now())) redraw(n => n + 1) },
    allow: () => gate.current(Date.now()),
  }
}

/** The bubbles: emoji, ×N past one, and up to 3 tiny faces; `faceOk(pubkey)` says whose picture may load (everyone
 *  else gets the blank disc, so a stranger's picture host learns nothing). */
export function ReactionOverlay({ bubbles, faceOk = () => false }) {
  if (!bubbles?.length) return null
  return (
    <div class="reaction-overlay" aria-live="polite" aria-atomic="false">
      {bubbles.map(x => (
        <span key={`${x.key}:${x.count}`} class={`reaction-bubble${x.mine ? " mine" : ""}`} aria-label={x.count > 1 ? `${x.emoji} ${x.count} times` : x.emoji}>
          <span class="reaction-emoji" aria-hidden="true">{x.emoji}</span>
          {x.count > 1 && <span class="reaction-count" aria-hidden="true">×{x.count}</span>}
          <span class="reaction-faces" aria-hidden="true">{x.faces.map(pk => <Avatar key={pk} pubkey={pk} size={16} load={faceOk(pk)} liveTap={false} />)}</span>
        </span>
      ))}
    </div>
  )
}

/** The quick bar: your default reaction first, then 🔥 😂 👏 ❤️ 😮 (🎉 when your default is one of those). */
export function ReactionBar({ onPick, label = "React" }) {
  return (
    <div class="reaction-bar" role="group" aria-label={label}>
      {quickBar(defaultReaction()).map(e => <button key={e} type="button" class="reaction-pick" aria-label={`React ${e}`} onClick={() => onPick(e)}>{e}</button>)}
    </div>
  )
}
