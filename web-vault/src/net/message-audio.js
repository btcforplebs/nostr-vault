// Audio in a message: a link to a sound file, or a locked one (net/dm-file.js). Reads the link only; it plays from a tap
// (components/play-audio.js).
import { isFileLink, parseFileLink } from "./dm-file.js"
import { meshHost } from "./mesh-host.js"

const AUDIO = /\.(?:mp3|m4a|ogg|wav|flac)$/i

/** -> { url, host, id, size?, locked? } for a link to audio, else null. `id`: the player's, never with the key in it. */
export function audioLink(s) {
  const f = isFileLink(s) ? parseFileLink(s) : null
  if (f ? !/^audio\//i.test(f.mime) : isFileLink(s) || !/^https?:/i.test(s) || meshHost(s)) return null
  try {
    const u = new URL(f?.url ?? s)
    if (!f && !AUDIO.test(u.pathname)) return null
    return { url: f?.url ?? s, host: u.host, id: `message:${f?.url ?? s}`, ...(f ? { locked: s, size: f.size } : {}) }
  } catch { return null }
}
