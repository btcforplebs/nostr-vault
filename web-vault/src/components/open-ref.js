// Where a filled card in a message goes on a tap (MessageCard.jsx): a stream to the player, a song to the music bar, a
// people list to its feed, a podcast episode plays like a song, a post or article to its thread. "sheet": a kind with no screen of its own (a listing, an
// emoji set), shown over the chat (MessageRefSheet.jsx). "" when there is nothing to open.
import { isPlayableLive, embeddedStream } from "../readers/live.js"
import { parseSong, songItem } from "../readers/nostr-music.js"
import { nostrEpisode } from "../readers/podcasts/podcast-discovery-index.js"
import { meshHost } from "../net/mesh-host.js"
import { playList } from "../readers/player.js"
import { quoteHash } from "../net/quotes.js"
import { rememberNoteRef } from "../net/note-lookup.js"
import { getProfile } from "../net/profiles.js"
import { OPEN_LIVE_EVENT } from "./useLiveRing.js"

const THREAD_KINDS = new Set([1, 6, 16, 20, 1068, 1111, 9802, 30023]) // what /feed keeps (net/sync.js FEED_KINDS)
const PEOPLE_LISTS = new Set([30000, 39089]) // net/feeds.js linkChoice

/** The player's item for a song or a podcast episode, or null. An episode opened from a message keeps no place on this
 *  device (its source is the message). */
export function playItem(ev) {
  const s = parseSong(ev)
  if (s && !s.deleted) return songItem(s, s.artist?.trim() || getProfile(s.pubkey)?.name || "Nostr")
  const e = ev.kind === 30054 ? nostrEpisode(ev) : null
  return e && !meshHost(e.audioUrl) ? { id: `message:${e.eventId}`, title: e.title || "Untitled episode", artist: getProfile(e.pubkey)?.name || "Podcast", art: e.imageUrl, mediaUrl: e.audioUrl,
    duration: e.duration ?? null, source: { kind: "message", id: null } } : null
}

/** -> "live" | "ended" | "song" | "list" | "thread" | "sheet" */
export function openPlan(ev, now = Math.floor(Date.now() / 1000)) {
  const stream = embeddedStream(ev)
  if (stream) return isPlayableLive(stream, now) ? "live" : "ended"
  if (playItem(ev)) return "song"
  if (PEOPLE_LISTS.has(ev.kind)) return "list"
  return THREAD_KINDS.has(ev.kind) ? "thread" : "sheet"
}

/** Opens it. -> what openPlan said, for the caller to show the sheet itself. */
export function openRef(ev) {
  const plan = openPlan(ev)
  if (plan === "live") dispatchEvent(new CustomEvent(OPEN_LIVE_EVENT, { detail: embeddedStream(ev) }))
  else if (plan === "song") playList([playItem(ev)], 0)
  else if (plan === "list") location.hash = `#/feed?list=${encodeURIComponent(`${ev.kind}:${ev.pubkey}:${ev.tags.find(t => t[0] === "d")?.[1] ?? ""}`)}`
  else if (plan === "thread") {
    // The thread starts from this copy, as from a quote card's (QuotedNote.jsx). Handed over in memory.
    rememberNoteRef(ev.id, { author: ev.pubkey, event: ev })
    location.hash = quoteHash(ev)
  }
  return plan
}
