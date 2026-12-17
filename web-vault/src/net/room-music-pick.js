// What "Play in room" plays and tells a voice room (room music step 2, Tod a04a8bbd; Android #3820 RoomMusicChoices):
// any song in the Audio tab or the player, not only your own. Pure, for tests; components/PlayInRoom.jsx draws the
// button, net/groups-voice.js playMusic plays it.
import { songNaddr } from "../readers/song-share.js"
import { trackPage } from "../readers/wavlake.js"
import { cleanLink } from "./room-nowplaying.js"

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const httpUrl = u => typeof u === "string" && /^https?:\/\//i.test(u)

/**
 * A Music player item (readers/player.js: a Wavlake song, a Nostr song, a plain audio link) as a room choice, or null
 * for what can't go into a room: a live stream, a minimized video, a podcast episode or web page, nothing to play.
 * The link the room hears: a Nostr song's `nostr:naddr1…` (`relays`: hints), a Wavlake song's wavlake.com track page
 * (as Android sends it), else the audio URL itself when it is https. -> { key, url, link, title }
 */
export function trackChoice(t, relays = []) {
  if (!t || t.live || t.video || !httpUrl(t.mediaUrl)) return null
  const kind = t.source?.kind
  if (kind && kind !== "nostrTrack") return null // episode, web page
  let link = ""
  if (kind === "nostrTrack") { const naddr = songNaddr(t.source.id, relays); link = naddr ? `nostr:${naddr}` : "" }
  else if (UUID.test(String(t.id ?? ""))) link = trackPage(t.id)
  else link = t.mediaUrl
  return { key: String(t.id ?? t.mediaUrl), url: t.mediaUrl, link: cleanLink(link), title: String(t.title ?? "") || "Song" }
}

/** Whether the room's own song is this choice (the button then reads "In room" and stops it). */
export const isPlayingChoice = (music, choice) => !!music && !!choice && music.url === choice.url

/** The Wavlake track id in a wavlake.com/track/<id> (or embed.wavlake.com) link, lowercased, else null. Android
 *  WavlakeLink.trackId. */
export function wavlakeTrackId(url) {
  let u
  try { u = new URL(String(url ?? "")) } catch { return null }
  const host = u.hostname.toLowerCase()
  if (host !== "wavlake.com" && !host.endsWith(".wavlake.com")) return null
  const parts = u.pathname.split("/").filter(Boolean)
  if (parts.length < 2 || parts[parts.length - 2].toLowerCase() !== "track") return null
  const id = parts[parts.length - 1]
  return UUID.test(id) ? id.toLowerCase() : null
}

/** A non-Nostr link as a Music player item (readers/player.js), for one tap from the room's now-playing row. */
export const urlItem = (url, name, author = null) => ({ id: `url:${url}`, title: name || "Audio file", artist: "", author, art: null, mediaUrl: url, duration: null })
