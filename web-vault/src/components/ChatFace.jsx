// The face beside someone's chat bubble (DMs, rooms and groups). Tapping it opens their profile, the same
// #/profile/<pk> page the feed's faces open (NoteCard). A stranger's picture still waits (`load`).
import { Avatar } from "./Avatar.jsx"

export const chatFaceHref = pubkey => `#/profile/${pubkey}`

export function ChatFace({ pubkey, load }) {
  return (
    <a class="dm-face" href={chatFaceHref(pubkey)} aria-label="Open profile">
      <Avatar pubkey={pubkey} size={28} load={load} />
    </a>
  )
}
