// "Now playing" in a group voice room (room music, RESEARCH/NV_ROOM_MUSIC_2026_12_16.md "Narrowed scope"): who is
// playing a song into the room, and a link to it. Pure, for tests; net/groups-voice.js sends and receives,
// net/room-music.js plays. Same wire on Apple (Tidy) and Android (Tao).
//
// The wire (house rule for room messages, net/voice-reactions.js: plain UTF-8, no JSON):
// - One reliable LiveKit data message on topic "nv.nowplaying". The payload is one line: the song's
//   `nostr:naddr1…` (a 36787 / 31337 song, readers/song-share.js songNaddr), or an `https://` URL of a non-Nostr track,
//   at most 1024 characters. An empty payload means stopped.
// - Not stored: the player sends it to the whole room when a song starts, to each newcomer alone when they join, and an
//   empty one when it stops. When the player leaves, everyone drops theirs.
// - The sender is the packet's participant identity's first 64 characters (its pubkey), never the payload.
// - Title, artist and art are never on the wire: the naddr is read the way song cards already are.
import { parseRef } from "./quotes.js"
import { SONG_KINDS } from "../readers/nostr-music.js"

export const NOWPLAYING_TOPIC = "nv.nowplaying"
/** The cap on the link (the naddr with its relay hints, or the URL). */
export const MAX_LINK_CHARS = 1024

const CLEAN = /^[^\s\u0000-\u001f\u007f]+$/

/** A song naddr as the wire carries it (`nostr:naddr1…`, lowercase), or "" when it isn't one. */
function songRef(text) {
  if (!/^nostr:naddr1[a-z0-9]+$/i.test(text)) return ""
  const q = parseRef(text.slice("nostr:".length).toLowerCase())
  return q?.type === "addr" && SONG_KINDS.includes(q.kind) ? text.toLowerCase() : ""
}

/** An https URL with a host, no spaces or control characters, else "". */
function httpsUrl(text) {
  if (!text.startsWith("https://") || !CLEAN.test(text)) return ""
  let u
  try { u = new URL(text) } catch { return "" }
  return u.protocol === "https:" && u.hostname ? text : ""
}

/** The link as sent: a song naddr or an https URL, ≤1024 characters; "" for anything else (and for none). */
export function cleanLink(link) {
  const text = typeof link === "string" ? link.trim() : ""
  if (!text || text.length > MAX_LINK_CHARS) return ""
  return songRef(text) || httpsUrl(text)
}

/** The bytes to send: the link, or empty for stopped (`link` null / ""). null when `link` is given but isn't one. */
export function encodeNowPlaying(link) {
  if (link == null || link === "") return new Uint8Array(0)
  const clean = cleanLink(link)
  return clean ? new TextEncoder().encode(clean) : null
}

/** A received packet -> { link } ("" = stopped), or null for another topic, not UTF-8, too long, or not a song naddr
 *  / https URL. */
export function decodeNowPlaying(payload, topic) {
  if (topic !== NOWPLAYING_TOPIC || !payload || payload.length > MAX_LINK_CHARS * 4) return null
  let text
  try { text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(payload) } catch { return null }
  if (text === "") return { link: "" }
  const link = cleanLink(text)
  return link ? { link } : null
}

/** What a link is: { kind: "song", ref } (quotes.js parseRef of the naddr) | { kind: "url", url, name } | null. `name`:
 *  the file's name from the URL's last path part, without a 64-hex Blossom hash ("Audio file" then). */
export function linkTarget(link) {
  const clean = cleanLink(link)
  if (!clean) return null
  if (clean.startsWith("nostr:")) return { kind: "song", ref: parseRef(clean.slice("nostr:".length)) }
  let name = ""
  try { name = decodeURIComponent(new URL(clean).pathname.split("/").filter(Boolean).pop() ?? "") } catch {}
  const bare = name.replace(/\.[a-z0-9]{1,5}$/i, "")
  return { kind: "url", url: clean, name: !bare || /^[0-9a-f]{64}$/i.test(bare) ? "Audio file" : bare }
}

/**
 * The room's now-playing list after a packet from `from` (a pubkey): their entry replaced, or dropped when `link` is
 * "". Newest first: when two play at once, the newest shows. Pure. -> [{ from, link, at }]
 */
export function withNowPlaying(list, from, link, at = Date.now()) {
  const rest = (list ?? []).filter(p => p.from !== from)
  return link ? [{ from, link, at }, ...rest] : rest
}

/** The list once the people in `here` (pubkeys still in the room) are all that is left. */
export const keepPresent = (list, here) => (list ?? []).filter(p => here.includes(p.from))
