// Where a filled card in a message goes on a tap (MessageCard.jsx): a stream to the player, a song to the music bar, a
// people list to its feed, a post or article to its thread. "sheet": a kind with no screen of its own (a listing, an
// emoji set, a podcast), shown over the chat (MessageRefSheet.jsx). "" when there is nothing to open.
import { isPlayableLive, embeddedStream } from "../readers/live.js"
import { parseSong, songItem } from "../readers/nostr-music.js"
import { playList } from "../readers/player.js"
import { quoteHash, quoteSource } from "../net/quotes.js"
import { rememberNoteRef } from "../net/note-lookup.js"
import { getProfile } from "../net/profiles.js"
import { OPEN_LIVE_EVENT } from "./useLiveRing.js"

const THREAD_KINDS = new Set([1, 6, 16, 20, 1068, 1111, 9802, 30023]) // what /feed keeps (net/sync.js FEED_KINDS)
const PEOPLE_LISTS = new Set([30000, 39089]) // net/feeds.js linkChoice

/** -> "live" | "ended" | "song" | "list" | "thread" | "sheet" */
export function openPlan(ev, now = Math.floor(Date.now() / 1000)) {
  const stream = embeddedStream(ev)
  if (stream) return isPlayableLive(stream, now) ? "live" : "ended"
  const song = parseSong(ev)
  if (song && !song.deleted) return "song"
  if (PEOPLE_LISTS.has(ev.kind)) return "list"
  return THREAD_KINDS.has(ev.kind) ? "thread" : "sheet"
}

/** Opens it. -> what openPlan said, for the caller to show the sheet itself. */
export async function openRef(ev) {
  const plan = openPlan(ev)
  if (plan === "live") dispatchEvent(new CustomEvent(OPEN_LIVE_EVENT, { detail: embeddedStream(ev) }))
  else if (plan === "song") { const s = parseSong(ev); playList([songItem(s, s.artist?.trim() || getProfile(s.pubkey)?.name || "Nostr")], 0) }
  else if (plan === "list") location.hash = `#/feed?list=${encodeURIComponent(`${ev.kind}:${ev.pubkey}:${ev.tags.find(t => t[0] === "d")?.[1] ?? ""}`)}`
  else if (plan === "thread") {
    // The thread starts from this copy, as from a quote card's (QuotedNote.jsx).
    rememberNoteRef(ev.id, { author: ev.pubkey, event: ev })
    await quoteSource()?.vault?.feed.event(ev).catch(() => {})
    location.hash = quoteHash(ev)
  }
  return plan
}
