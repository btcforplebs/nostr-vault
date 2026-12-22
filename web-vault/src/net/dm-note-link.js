// A nostr:note / nevent / naddr in a private message (DM or group chat). Nothing in a message reaches the network on
// its own (NoteText `dm`), so it is never a card that loads by itself: NoteText draws its card only when the note is
// already in memory, and otherwise a "Note" link that fetches it only when tapped. A group's naddr is not a note: it
// opens the group (NoteText's group link), so it gives null here, as a profile or a broken reference does.
// iOS twin: MessageMentions.noteLinks / noteID; Android: MessageMentionText.
import { parseRef } from "./quotes.js"
import { GROUP_KINDS } from "./group-ref.js"
import { threadHash } from "./thread-link.js"

/** -> { q, hash } for a note (hash: its thread page, which fetches it), { q, hash: null } for an addressable event
 *  (fetched on the tap, then its thread), or null. */
export function dmNoteLink(ref) {
  const q = parseRef(String(ref ?? ""))
  if (!q || q.type === "profile") return null
  if (q.type === "addr" && q.kind === GROUP_KINDS.metadata) return null
  return { q, hash: q.type === "note" ? threadHash(q.id) : null }
}
