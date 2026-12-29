// The line over a chat's first message: older ones are on their way, or a relay didn't answer and can be asked again.
// Once there is nothing older it says so. Its height is always there, so the messages under it don't move.
import { Spinner } from "./Loading.jsx"
import { wordsFor } from "../screens/MessagesOlder.jsx"

/** `atTop`: the first message held is drawn. `older`: { busy, failed: "" | who didn't answer, done }. */
export function ChatOlder({ atTop, older, load }) {
  if (!atTop) return <div class="chat-older" />
  if (older.busy) return <div class="chat-older" role="status"><Spinner /> Loading older messages…</div>
  if (older.failed) return <div class="chat-older" role="status">Older messages may be missing: {older.failed} didn't answer. <button type="button" class="small" onClick={() => load({ retry: true })}>Try again</button></div>
  return <div class="chat-older muted">{older.done ? "Start of this chat" : ""}</div>
}

/** The same over a private chat's first message (MessagesOlder.jsx useOlder). `loaded`: the newest messages are in. */
export function DmOlder({ atTop, older, loaded }) {
  if (!atTop || !loaded) return <div class="chat-older" />
  const words = wordsFor(older)
  return (
    <div class={`chat-older${words ? "" : " muted"}`} role="status">
      {older.busy && <Spinner />} {words ? words.text : "Start of this chat"} {words?.button && <button type="button" class="small" onClick={() => older.load({ retry: true })}>{words.button}</button>}
    </div>
  )
}
