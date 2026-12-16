// What "Play music" offers in a voice room, and what each choice plays and tells the room (RESEARCH
// NV_ROOM_MUSIC_2026_12_16.md "Narrowed scope"): your own Nostr songs, and the audio files on your media servers (your
// Vault). Pure, for tests; components/RoomMusic.jsx draws it, net/groups-voice.js playMusic plays it.
import { songNaddr } from "../readers/song-share.js"
import { latestSongs, parseSong, SONG_KINDS } from "../readers/nostr-music.js"
import { publicSource } from "../box/box-media.js"
import { cleanLink, linkTarget } from "./room-nowplaying.js"

/** A song (nostr-music.js parseSong) as a choice: plays its audio, tells the room its naddr (`relays`: hints, the
 *  account's write relays). -> { key, url, link, title, artist } */
export function songChoice(song, relays = []) {
  const naddr = songNaddr(song.address, relays)
  return { key: song.address, url: song.audioUrl, link: cleanLink(naddr ? `nostr:${naddr}` : ""), title: song.title, artist: song.artist ?? "" }
}

/** An audio file on your media servers as a choice: plays from where Media lists it, and tells the room a link
 *  anyone can open (a public server's copy). One only the box on your LAN holds plays with no link: the room still
 *  hears it, nobody can open it. -> { key, url, link, title, artist } */
export function blobChoice(blob) {
  let link = ""
  try { link = cleanLink(publicSource(blob) ?? "") } catch {}
  const title = linkTarget(blob.url)?.name ?? "Audio file"
  return { key: blob.sha256, url: blob.url, link, title, artist: "" }
}

/** Your own songs from what the vault and the relays returned (events), newest version each, deleted ones out. */
export const ownSongs = (events, me) =>
  latestSongs((events ?? []).filter(e => SONG_KINDS.includes(e?.kind) && e.pubkey === me).map(parseSong).filter(Boolean))

/** The audio files among Media's blobs (blossom-gallery.js listBlobs), newest first as listed. */
export const audioBlobs = blobs => (blobs ?? []).filter(b => b?.kind === "audio")

/** A non-Nostr link as a Music player item (readers/player.js), for one tap from the room's now-playing row. */
export const urlItem = (url, name, author = null) => ({ id: `url:${url}`, title: name || "Audio file", artist: "", author, art: null, mediaUrl: url, duration: null })
