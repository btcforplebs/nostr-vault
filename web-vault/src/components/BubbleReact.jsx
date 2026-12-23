// Reacting to a message (Messages step 4; Apple MessageReactionMenu, #2994): hold a bubble (or right-click it) for the
// tapback bar in Apple's and Android's order: the feed's quick emoji, "More emoji" (+, the feed's emoji picker, your
// custom emoji included), then Reply and Copy. Picking an emoji you already put there takes it back (a kind 5,
// dm-react.js / groups.js). Whatever didn't go out says so under the box.
import { useEffect, useRef, useState } from "preact/hooks"
import { EmojiPicker, TAPBACK } from "./ReactionButton.jsx"
import { pickAction } from "../net/msg-reactions.js"
import { ReactionChips } from "./ReactionChips.jsx"
import { AXIS_LOCK, SWIPE_AT, useSwipeReply } from "./swipe-reply.js"
import { copyMessage } from "./copy-message.js"
import { copyText as messageCopy } from "../net/message-line.js"

const HOLD_MS = 350

/** Press-and-hold / right-click on a bubble. -> { open, close, bind (props for the bubble) } */
export function useBubbleHold(enabled) {
  const [open, setOpen] = useState(false)
  const timer = useRef(null), held = useRef(false), start = useRef(null)
  const clear = () => clearTimeout(timer.current)
  useEffect(() => clear, [])
  const bind = !enabled ? {} : {
    onPointerDown: e => { if (e.button !== 0) return; held.current = false; start.current = [e.clientX, e.clientY]; clear(); timer.current = setTimeout(() => { held.current = true; setOpen(true) }, HOLD_MS) },
    // A finger that moves (a scroll, a swipe to reply) isn't holding.
    onPointerMove: e => { const s = start.current; if (s && Math.hypot(e.clientX - s[0], e.clientY - s[1]) > AXIS_LOCK) { start.current = null; clear() } },
    onPointerUp: clear, onPointerLeave: clear, onPointerCancel: clear,
    onContextMenu: e => { e.preventDefault(); clear(); setOpen(true) },
    // The tap that ends a hold opens nothing inside the bubble (a link, a name).
    onClickCapture: e => { if (held.current) { held.current = false; e.preventDefault(); e.stopPropagation() } },
  }
  return { open, close: () => setOpen(false), bind }
}

/** The bar over a held bubble. `chips`: its chips (msg-reactions.js, `mineIds` yours). `onPick(action)`: pickAction's
 *  result, with `custom` ({ code, url }) for a custom emoji. `copyText`: the message's text, for Copy (none: no Copy). */
export function BubbleReactBar({ ctx, chips, mine = false, onPick, onReply = null, copyText = "", onClose }) {
  const [picker, setPicker] = useState(false)
  const ref = useRef(null)
  useEffect(() => {
    if (picker) return
    const away = e => { if (!ref.current?.contains(e.target)) onClose() }
    const esc = e => { if (e.key === "Escape") onClose() }
    addEventListener("pointerdown", away); addEventListener("keydown", esc)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", esc) }
  }, [picker])
  const yours = new Set((chips ?? []).filter(c => c.mineIds?.length).map(c => c.emoji))
  const pick = (emoji, custom = null) => { setPicker(false); onClose(); onPick({ ...pickAction(chips, emoji), ...(custom ? { custom } : {}) }) }
  if (picker) return <EmojiPicker ctx={ctx} current={[...yours][0]} onPick={pick} onClose={() => { setPicker(false); onClose() }} />
  return (
    <div ref={ref} class={`msg-tapback${mine ? " mine" : ""}`} role="menu" aria-label={onPick ? "React to this message" : "Message actions"} onClick={e => e.stopPropagation()}>
      {onPick && TAPBACK.map(e => <button key={e} type="button" role="menuitem" class={yours.has(e) ? "on" : ""} aria-label={yours.has(e) ? `${e}, your reaction. Take it back` : `React ${e}`} onClick={() => pick(e)}>{e}</button>)}
      {onPick && <button type="button" role="menuitem" class="tapback-more" aria-label="More emoji" title="More emoji" onClick={() => setPicker(true)}>+</button>}
      {onReply && <button type="button" role="menuitem" class="tapback-reply" aria-label="Reply" title="Reply" onClick={() => { onClose(); onReply() }}><ReplyArrow /></button>}
      {copyText && <button type="button" role="menuitem" class="tapback-reply tapback-copy" aria-label="Copy" title="Copy" onClick={() => { onClose(); copyMessage(messageCopy(copyText)) }}><CopyIcon /></button>}
    </div>
  )
}

/** The reply arrow (SF Symbol arrowshape.turn.up.left), for the hold bar and behind a swiped bubble. */
export const ReplyArrow = () => (
  <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">
    <path d="M9 14 4 9l5-5" /><path d="M4 9h10.5a5.5 5.5 0 0 1 0 11H11" />
  </svg>
)

/** The copy icon (SF Symbol doc.on.doc). */
const CopyIcon = () => (
  <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
    <rect x="9" y="9" width="11" height="11" rx="2" /><path d="M5 15V6a2 2 0 0 1 2-2h9" />
  </svg>
)

// Both gestures on one bubble: each handler of the hold runs, then the swipe's.
const both = (a, b) => {
  const out = { ...a }
  for (const [k, f] of Object.entries(b)) out[k] = a[k] ? e => { a[k](e); f(e) } : f
  return out
}

/** A message bubble you can react to: the bubble (`class`), its chips on the corner, and the bar while held. `react`
 *  null: this one can't take a reaction (still sending, failed, or this sign-in can't sign). `onReply`: swipe it left
 *  (swipe-reply.js), or pick Reply in the hold bar, to reply to it; null where replies aren't offered. `load(pubkeys)`:
 *  may a chip's custom emoji picture load. `copyText`: the message's text, for Copy in the hold bar. A right-click on
 *  desktop opens the same bar (useBubbleHold). */
export function ReactBubble({ ctx, class: cls, dataId, chips, mine = false, react = null, onReply = null, copyText = "", load, children }) {
  const text = String(copyText ?? "").trim() ? copyText : ""
  const hold = useBubbleHold(!!react || !!onReply || !!text)
  const swipe = useSwipeReply(onReply)
  const style = swipe.offset ? { transform: `translateX(${-swipe.offset}px)` } : undefined
  return (
    <div ref={swipe.ref} class={`${cls}${chips?.length ? " has-reactions" : ""}${onReply ? " can-swipe" : ""}${swipe.active ? " swiping" : ""}`} style={style} data-id={dataId} {...both(hold.bind, swipe.bind)}>
      {children}
      <ReactionChips chips={chips} mine={mine} load={load} />
      {swipe.offset > 0 && <span class={`swipe-reply-arrow${swipe.armed ? " armed" : ""}`} style={{ opacity: Math.min(1, swipe.offset / SWIPE_AT) }} aria-hidden="true"><ReplyArrow /></span>}
      {hold.open && (react || onReply || text) && <BubbleReactBar ctx={ctx} chips={chips} mine={mine} onPick={react} onReply={onReply} copyText={text} onClose={hold.close} />}
    </div>
  )
}
