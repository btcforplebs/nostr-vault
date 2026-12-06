// Turns a boosted row's GUIDs into something to draw and open (NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md §4b.5).
// Neither the receipt nor the note carries a title or cover, so the tile resolves locally, with no directory:
// - a Nostr episode your follows publish (NIP-F4 54 / podstr 30054) whose `i` names the same item GUID;
// - a feed this page already knows (your shows, feeds people share) whose `<podcast:guid>` is the boosted show, or
//   whose URL gives that GUID (podcast-id.js feedGuid: most feeds' GUID is the UUIDv5 of their URL). Once that feed
//   is loaded, the boosted item is looked up in it.
// What doesn't resolve stays a text tile: the booster's words, and the boost's own link opened only when tapped.
// Podcast Index has no keyless GUID -> feed URL lookup (value/bypodcastguid returns only a feed id), so it isn't used.
//
// tile: { key, title, art, ref (show ref to load or open) | null, episode (episode ref) | null, link | null, row }
import { episodeFromFeed, episodeFromNostr, hostLabel } from "./podcast-episode-ref.js"
import { feedGuid } from "./podcast-id.js"
import { httpUrl } from "./podcast-spam.js"

/** show GUID -> feed URL, for the feeds the page knows. `stateOf(url)`: the loader's held state, or null. */
export function feedsByGuid(urls, stateOf = () => null) {
  const out = new Map()
  for (const url of urls) {
    if (!url) continue
    try { const g = feedGuid(url); if (!out.has(g)) out.set(g, url) } catch { /* not a URL */ }
    const declared = stateOf(url)?.feed?.guid
    if (declared) out.set(declared, url)
  }
  return out
}

/** item GUID -> { ep, show } for the Nostr episodes in the discovery result. */
export function nostrEpisodesByGuid(shows = []) {
  const out = new Map()
  for (const show of shows) for (const ep of show.episodes ?? []) {
    for (const id of ep.podcastIds ?? []) if (id.type === "episode" && !out.has(id.guid)) out.set(id.guid, { ep, show })
  }
  return out
}

/** "Song" for a Fountain track link, else "Episode". */
const kindWord = hint => (/\/(track|album)\//.test(hint ?? "") ? "Song" : "Episode")

export function boostTile(row, { feeds = new Map(), nostrEpisodes = new Map(), stateOf = () => null }) {
  const guid = row.podcastId.guid
  const isEpisode = row.podcastId.type === "episode"
  const base = { key: row.key, row, ref: null, episode: null, link: null }
  const nostr = isEpisode ? nostrEpisodes.get(guid) : null
  if (nostr) {
    const episode = episodeFromNostr(nostr.ep, nostr.show)
    if (episode) return { ...base, title: episode.title, art: episode.artUrl, ref: { type: "nostr", pubkey: nostr.show.pubkey }, episode }
  }
  const showGuid = isEpisode ? row.showId?.guid : guid
  const url = showGuid ? feeds.get(showGuid) : null
  if (url) {
    const held = stateOf(url)
    const feed = held?.feed
    const item = feed && isEpisode ? (feed.episodes ?? []).find(e => e.guid === guid) : null
    const episode = item ? episodeFromFeed(item, feed, url) : null
    if (episode) return { ...base, title: episode.title, art: episode.artUrl, ref: { type: "feed", url }, episode }
    if (held?.state !== "failed") return { ...base, title: feed?.title || hostLabel(url), art: httpUrl(feed?.imageUrl), ref: { type: "feed", url } }
  }
  const words = row.messages[0]?.text
  return { ...base, title: words ? (words.length > 80 ? words.slice(0, 79) + "…" : words) : `${kindWord(row.hint)} on ${hostLabel(row.hint) || "Nostr"}`, art: null, link: httpUrl(row.hint) }
}
