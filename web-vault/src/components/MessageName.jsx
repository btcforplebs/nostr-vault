// A person's name anywhere in Messages: the lists, requests, chats, quotes and the desktop peek. As AuthorName
// (NoteCard.jsx), but a custom emoji in it is a picture only when it's one of your own and already here, the rule for a
// message's own words (net/message-emoji.js): showing a name asks nobody for anything.
import { npubEncode } from "nostr-tools/nip19"
import { heldEmojiNodes } from "./CustomEmoji.jsx"
import { useProfile } from "./useProfile.js"
import { heldPictures } from "../net/message-emoji.js"

export function MessageName({ pubkey }) {
  const p = useProfile(pubkey)
  return <span class="author-name">{heldEmojiNodes(p?.display_name || p?.name || npubEncode(pubkey).slice(0, 12) + "…", heldPictures(p?.emoji), "n")}</span>
}
