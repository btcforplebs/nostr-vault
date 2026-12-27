// Replies in a DM or a multi-person DM (net/dm-reply.js): the quote at the top of a reply's bubble, and the
// "Replying to" bar over the box while you write one (Apple DMThreadView's reply bar).
import { MessageName } from "./MessageName.jsx"
import { lastPreview } from "../net/dms.js"
import { scrollerOf } from "./chat-scroll.js"
import { scrollMove } from "./motion.js"
import { ReplyArrow } from "./BubbleReact.jsx"

const Who = ({ pubkey, me }) => (pubkey === me ? <span class="author-name">You</span> : <MessageName pubkey={pubkey} />)

/** Scroll the parent's bubble into view and flash it. Their bubbles sit in a .dm-line carrying the id. */
export function jumpTo(id, doc = globalThis.document) {
  const row = doc?.querySelector(`.dm-thread [data-id="${CSS.escape(id)}"]`)
  if (!row) return false
  const bubble = row.classList.contains("dm-bubble") ? row : row.querySelector(".dm-bubble") ?? row
  const pane = scrollerOf(bubble)
  scrollMove(pane, () => {
    const box = bubble.getBoundingClientRect(), top = pane?.getBoundingClientRect().top ?? 0
    return bubble.isConnected ? box.top + box.height / 2 - top - (pane?.clientHeight ?? innerHeight) / 2 : null
  })
  bubble.classList.remove("reply-flash"); void bubble.offsetWidth; bubble.classList.add("reply-flash")
  setTimeout(() => bubble.classList.remove("reply-flash"), 1200)
  return true
}

/** The quote on a reply's bubble. `parent` null: the message it answers isn't here (not opened yet, or blocked).
 *  `show(id)`: goes to it, drawn or not (chat-pages.js). */
export function DmReplyQuote({ parent, me, show = jumpTo }) {
  if (!parent) return <span class="dm-quote missing"><span class="dm-quote-text">Reply to a message that isn't here</span></span>
  return (
    <button type="button" class="dm-quote" onClick={e => { e.stopPropagation(); show(parent.id) }}
      aria-label={`Reply to ${parent.from === me ? "your message" : "their message"}: ${lastPreview(parent.content)}. Show it`}>
      <span class="dm-quote-who"><Who pubkey={parent.from} me={me} /></span>
      <span class="dm-quote-text">{lastPreview(parent.content)}</span>
    </button>
  )
}

/** Over the box while a reply is being written: who and what it answers, and × to write a plain message instead. */
export function DmReplyBar({ parent, me, onCancel }) {
  return (
    <div class="dm-reply-bar" role="status">
      <span class="dm-reply-icon" aria-hidden="true"><ReplyArrow /></span>
      <span class="dm-reply-what">
        <span class="dm-reply-who">Replying to {parent.from === me ? <span class="author-name">yourself</span> : <Who pubkey={parent.from} me={me} />}</span>
        <span class="dm-quote-text">{lastPreview(parent.content)}</span>
      </span>
      <button type="button" class="dm-reply-cancel" onClick={onCancel} aria-label="Cancel reply">×</button>
    </div>
  )
}
