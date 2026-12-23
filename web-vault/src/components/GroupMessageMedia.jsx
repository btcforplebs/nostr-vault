// A group message's words and its photos and videos (Apple Views/Groups/GroupBubble.swift, #3166/#3171): the links
// sendGroupMedia put at its end, one per line, drawn under the words; several as a 2-column grid. Only for a sender
// whose pictures may load (you, a follow, or one you revealed); otherwise the text as before, each picture behind a
// tap (NoteText dm), so a stranger's message never tells their server you read it. A video shows its still until tapped
// and loads ahead only when it is 10 MB or less (EngineVideo.jsx): the NV GANG chat read 63 MB of video on open.
import { NoteText } from "./NoteText.jsx"
import { mediaType } from "../net/media.js"
import { splitTrailingMedia } from "../net/group-photo.js"
import { meshHost } from "../net/mesh-host.js"
import { useGroupAttachStyles } from "./group-attach-styles.js"
import { EngineVideo } from "./EngineVideo.jsx"
import { EnginePhoto } from "./EnginePhoto.jsx"

/** The message's trailing media to draw, or null to leave it all to NoteText. */
export function groupMessageMedia(text, open) {
  if (!open) return null
  const { words, media } = splitTrailingMedia(text)
  const drawn = media.filter(u => !meshHost(u) && mediaType(u))
  return drawn.length === media.length && media.length ? { words, media } : null
}

/** `tags`: the message's, for its custom emoji. A group has no requests, so its invoices always offer Pay. */
export function GroupMessageMedia({ text, open, tags }) {
  useGroupAttachStyles()
  const split = groupMessageMedia(text, open)
  if (!split) return <NoteText content={text} tags={tags} depth={1} dm images={open} pay />
  return <>
    {split.words && <NoteText content={split.words} tags={tags} depth={1} dm images={open} pay />}
    <div class={`group-media${split.media.length > 1 ? " many" : ""}`}>
      {split.media.map((u, i) => mediaType(u) === "video"
        ? <EngineVideo key={u + i} url={u} />
        : <a key={u + i} href={u} target="_blank" rel="noopener noreferrer"><EnginePhoto url={u} alt={`Photo ${i + 1}`} /></a>)}
    </div>
  </>
}
