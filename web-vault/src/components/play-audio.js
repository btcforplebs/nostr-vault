// Plays a message's audio (net/message-audio.js) in the page's one player (readers/player.js), from a tap. A locked file
// is fetched, checked and opened in memory then, and the player lets the open copy go when it stops. Nothing about it is
// written to this device.
import { openFileLink } from "../net/dm-file.js"
import { current, playerState, playList, stop, toggle } from "../readers/player.js"
import { holdBlob } from "../readers/blob-hold.js"

const item = (a, mediaUrl) => ({ id: a.id, title: "Audio", artist: a.host, art: null, mediaUrl, duration: null, source: { kind: "message", id: null } })

let turn = 0 // the last play tapped, so a file still arriving never takes over from a later one
/** Play, or pause it when it is the one playing. Throws when a locked file can't be fetched or opened. */
export async function playAudio(a, { onProgress, signal, open = openFileLink } = {}) {
  const mine = ++turn, before = current()?.id
  if (before === a.id) { if (!playerState().error) return toggle(); stop() } // one that failed starts over
  if (!a.locked) return playList([item(a, a.url)])
  const now = current()?.id, blob = await open(a.locked, { onProgress, signal })
  if (!/^audio\//i.test(blob.type)) throw new Error("not audio")
  if (signal?.aborted || mine !== turn || current()?.id !== now) return
  const url = URL.createObjectURL(blob)
  holdBlob(url) // the player's: player.js lets it go
  playList([item(a, url)])
}
