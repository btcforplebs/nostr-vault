// Where a boost note's episode is, in this browser (iPhone BoostNoteResolver.swift, Android BoostNoteResolver.kt).
//
// The boost carries GUIDs, not a feed address. The feed is one this page knows (your shows, and the feeds and Nostr
// episodes the Podcasts page found), or the one the boost's web page names, when that site lets a browser read it. Most
// don't (onlyboosts.social, boostmebitch.com and fountain.fm, 12-23), and the phones' other way, Podcast Index, needs a
// secret key, which a web page can't hold. A boost that can't be found keeps its web link.
//
// Nothing is downloaded while scrolling except the link card's own page read; the feed is read when Play is tapped.
import { episodeFromFeed, episodeFromNostr, hostLabel } from "./podcast-episode-ref.js"
import { playableEpisodes } from "./podcast-feed.js"
import { loadShow, showState } from "./podcast-feed-loader.js"
import { nostrEpisodesByGuid } from "./podcast-boost-tiles.js"
import { feedGuid } from "./podcast-id.js"
import { httpUrl } from "./podcast-spam.js"
import { allSubs } from "./podcast-subscriptions.js"
import { boostedItem } from "./boost-note.js"

const same = (a, b) => !!a && !!b && a.toLowerCase() === b.toLowerCase()
/** A feed's GUID is certain when it is the UUIDv5 of its address. One a feed only declares is that feed's own claim. */
const bound = (url, guid) => { try { return same(feedGuid(url), guid) } catch { return false } }
const heldFeed = url => showState({ type: "feed", url })

/**
 * -> { episode } to play, { feedUrl } to read first, each with { art, place }; or null.
 * `subs`: your subscriptions (podcast-subscriptions.js list); `found`: the Podcasts page's discovery, or null;
 * `page`: the boost page's preview (link-preview.js), or null.
 */
export function findEpisode(boost, { subs, found = null, page = null, stateOf = heldFeed } = {}) {
  const nostr = boost.itemGuid ? nostrEpisodesByGuid(found?.shows).get(boost.itemGuid) : null
  const own = nostr && episodeFromNostr(nostr.ep, nostr.show)
  if (own) return { episode: own, art: own.artUrl, place: "Podcasts" }
  const mine = subs ? allSubs(subs).filter(s => s.type === "feed").map(s => s.url) : []
  const known = [...mine, ...(found?.feeds ?? []).map(f => f.url)]
  // A declared GUID counts for a show you chose; anyone's feed can declare it.
  const url = boost.showGuid && (known.find(u => bound(u, boost.showGuid)) ?? mine.find(u => same(stateOf(u)?.feed?.guid, boost.showGuid)))
  return (url && inFeed(boost, url, stateOf)) || (page?.feed ? inFeed(boost, page.feed, stateOf, page.image) : null)
}

function inFeed(boost, url, stateOf, art = null) {
  const held = stateOf(url), feed = held?.feed
  if (!feed) return held?.state === "failed" ? null : { feedUrl: url, art, place: "Podcasts" }
  // The feed must carry the note's own show GUID, so a page can't send Play to some other feed.
  if (feed.isBlocked || (boost.showGuid && !same(feed.guid, boost.showGuid))) return null
  const item = boostedItem(boost, playableEpisodes(feed)), episode = item && episodeFromFeed(item, feed, url)
  if (!episode) return null
  // A GUID that is only the feed's claim: the row names where it really plays from.
  return { episode, art: episode.artUrl ?? httpUrl(feed.imageUrl), place: bound(url, feed.guid) ? "Podcasts" : hostLabel(url) }
}

/** Play tapped on a boost whose feed isn't read yet. -> the episode, or null */
export async function readEpisode(boost, at, known, { load = loadShow } = {}) {
  if (at?.episode) return at.episode
  if (!at?.feedUrl) return null
  await load({ type: "feed", url: at.feedUrl })
  return findEpisode(boost, known)?.episode ?? null
}
