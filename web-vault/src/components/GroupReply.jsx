// Replies in a group chat (net/group-reply.js; Apple Views/Groups/GroupReplyViews.swift): the quote at the top of a
// reply's bubble, and the "Replying to" bar over the box. Same look as a DM's (DmReply.jsx, dms.css). A parent still
// folded behind Reveal (group-web-fold.js) shows no words and no NIP-30 name pictures, as its folded row doesn't.
import { npubEncode } from "nostr-tools/nip19"
import { MessageName } from "./MessageName.jsx"
import { ReplyArrow } from "./BubbleReact.jsx"
import { jumpTo } from "./DmReply.jsx"
import { useProfile } from "./useProfile.js"
import { lastPreview } from "../net/dms.js"
import { groupPreviewText } from "../net/group-photo.js"
import { HIDDEN_QUOTE } from "../net/group-reply.js"

/** The parent's line: its words without a trailing photo link, short ("Photo" when that's all it is). */
export const groupReplyLine = text => lastPreview(groupPreviewText(text))

function PlainName({ pubkey }) {
  const p = useProfile(pubkey)
  return <span class="author-name">{p?.display_name || p?.name || npubEncode(pubkey).slice(0, 12) + "…"}</span>
}
const Who = ({ pubkey, me, hidden }) =>
  pubkey === me ? <span class="author-name">You</span> : hidden ? <PlainName pubkey={pubkey} /> : <MessageName pubkey={pubkey} />

/** The quote on a reply's bubble. `parent` null: the message it answers isn't loaded (older, deleted, or blocked).
 *  `hidden`: the parent is folded; tapping still shows where it is, its Reveal pill. `show(id)`: goes to it, drawn or not (chat-pages.js). */
export function GroupReplyQuote({ parent, hidden = false, me, show = jumpTo }) {
  if (!parent) return <span class="dm-quote missing"><span class="dm-quote-text">Reply to a message that isn't here</span></span>
  const line = hidden ? HIDDEN_QUOTE : groupReplyLine(parent.text)
  return (
    <button type="button" class={`dm-quote${hidden ? " hidden" : ""}`} onClick={e => { e.stopPropagation(); show(parent.id) }}
      aria-label={`Reply to ${parent.from === me ? "your message" : "their message"}: ${line}. Show it`}>
      <span class="dm-quote-who"><Who pubkey={parent.from} me={me} hidden={hidden} /></span>
      <span class="dm-quote-text">{line}</span>
    </button>
  )
}

/** Over the box while a reply is being written: who and what it answers, and × to write a plain message instead. */
export function GroupReplyBar({ parent, me, onCancel }) {
  return (
    <div class="dm-reply-bar" role="status">
      <span class="dm-reply-icon" aria-hidden="true"><ReplyArrow /></span>
      <span class="dm-reply-what">
        <span class="dm-reply-who">Replying to {parent.from === me ? <span class="author-name">yourself</span> : <Who pubkey={parent.from} me={me} />}</span>
        <span class="dm-quote-text">{groupReplyLine(parent.text)}</span>
      </span>
      <button type="button" class="dm-reply-cancel" onClick={onCancel} aria-label="Cancel reply">×</button>
    </div>
  )
}
