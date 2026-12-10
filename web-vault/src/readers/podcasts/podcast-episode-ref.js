// One episode as the Podcasts tab shows and plays it, from an RSS item or a Nostr episode event, so both share the
// episode page and the player (Audio plan B6; iPhone PodcastEpisodeRef.swift, Android PodcastEpisodeRef.kt).
//
// show ref: { type: "feed", url } | { type: "nostr", pubkey }
// episode ref: { playKey, title, showTitle, show, audioUrl, artUrl, duration, published, summary, link, podcastId,
//               podcaster (hex or null), linkedByFeed }
import { decode } from "nostr-tools/nip19"
import { episodeAudioUrl, episodePodcastId } from "./podcast-feed.js"
import { httpUrl } from "./podcast-spam.js"

/** The podcaster an RSS feed names (its npub, a claim by the feed, never verified) as hex, or null. */
export function feedPodcaster(feed) {
  try { const d = decode(feed?.linkedNpub ?? ""); return d.type === "npub" ? d.data : null } catch { return null }
}

/**
 * The key that follows an episode across visits: the item guid when there is one, so the remembered place and an RSS
 * episode and its Nostr twin share one place. A guid-less RSS item uses its audio URL, a guid-less Nostr episode its
 * event id. Neither of those is a NIP-73 ID, so they get no comments (podcastId stays null).
 */
/** "Show website" for an RSS show: the feed's <channel><link>, only if it is http(s) (a feed can write javascript:). */
export const feedWebsite = feed => httpUrl(feed?.link)

export function episodeFromFeed(ep, feed, feedUrl) {
  if (!ep || ep.isBlocked) return null
  const audio = episodeAudioUrl(ep)
  if (!audio) return null
  const id = episodePodcastId(ep)
  return {
    playKey: id?.guid ?? audio, title: ep.title || "Untitled episode", showTitle: feed.title || "Podcast",
    show: { type: "feed", url: feedUrl }, audioUrl: audio, artUrl: httpUrl(ep.imageUrl ?? feed.imageUrl),
    duration: ep.duration ?? null, published: ep.published ?? null, summary: ep.summary ? plainText(ep.summary) : null,
    link: httpUrl(ep.link), podcastId: id, podcaster: feedPodcaster(feed), linkedByFeed: true,
  }
}

export function episodeFromNostr(ep, show) {
  const audio = httpUrl(ep?.audioUrl)
  if (!audio) return null
  const id = ep.podcastIds.find(x => x.type === "episode") ?? null
  return {
    playKey: id?.guid ?? `nostr:${ep.eventId}`, title: ep.title || "Untitled episode", showTitle: show.title || "Podcast",
    show: { type: "nostr", pubkey: show.pubkey }, audioUrl: audio, artUrl: httpUrl(ep.imageUrl ?? show.imageUrl),
    duration: ep.duration ?? null, published: ep.published ?? null, summary: ep.summary ? plainText(ep.summary) : null,
    link: null, podcastId: id, podcaster: show.pubkey, linkedByFeed: false,
  }
}

/** The player's item for an episode (player.js). `source.id` is the NIP-73 guid, or null for a guid-less episode, so
 *  comments (audio-comments.js playerTarget) never point at an audio URL. Speed, skip and resume follow source.kind. */
export const episodeItem = ref => ({
  id: `podcast:${ref.playKey}`, title: ref.title, artist: ref.showTitle, art: ref.artUrl, mediaUrl: ref.audioUrl,
  duration: ref.duration, pageUrl: ref.link, source: { kind: "episode", id: ref.podcastId?.guid ?? null },
})

const NAMED = { nbsp: " ", quot: "\"", apos: "'", lt: "<", gt: ">", amp: "&" }

/** Show notes arrive as HTML; the tab shows them as plain text. Entities are decoded once, after tags are gone, so
 *  "&lt;b&gt;" reads as "<b>", never as a tag. */
export function plainText(html) {
  return String(html ?? "")
    .replace(/<\s*(br|\/p|\/div|\/li|\/h[1-6])\s*\/?\s*>/gi, "\n")
    .replace(/<[^>]+>/g, "")
    .replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (m, e) => {
      if (e[0] !== "#") return NAMED[e.toLowerCase()] ?? m
      const n = e[1].toLowerCase() === "x" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10)
      try { return String.fromCodePoint(n) } catch { return m }
    })
    .replace(/[ \t]+\n/g, "\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim()
}

/** "1 h 4 min", "38 min", "45 s". */
export function durationLabel(seconds) {
  if (!(seconds > 0)) return ""
  const h = Math.floor(seconds / 3600), m = Math.floor((seconds % 3600) / 60)
  if (h > 0) return m > 0 ? `${h} h ${m} min` : `${h} h`
  return m > 0 ? `${m} min` : `${Math.floor(seconds)} s`
}

/** "Listed by Alice and 3 others" for a discovery row. `nameOf(pubkey)` gives a display name or "". */
export function peopleLine(people, verb, nameOf = () => "") {
  const first = people?.pubkeys?.[0]
  if (!first) return ""
  const name = nameOf(first) || "someone"
  const others = people.pubkeys.length - 1
  return others > 0 ? `${verb} by ${name} and ${others} other${others === 1 ? "" : "s"}` : `${verb} by ${name}`
}

/** "example.com" for a link row. */
export const hostLabel = url => { try { return new URL(url).hostname.replace(/^www\./, "") } catch { return "" } }
