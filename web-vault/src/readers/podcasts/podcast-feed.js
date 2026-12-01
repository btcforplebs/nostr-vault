// One show, read in the browser from the show's own RSS feed (Audio plan B4; iPhone PodcastFeed.swift +
// PodcastFeedParser.swift, Android PodcastFeed.kt + PodcastFeedParser.kt). No directory and no proxy (plan §8): the app
// fetches the one feed the user opens and parseFeed turns it into a plain object. Namespaces are matched by URI, so a
// feed that binds iTunes to an odd prefix still reads.
//
// feed: { feedUrl, title, author, summary, link, imageUrl, language, medium, license, declaredGuid, guid, isBlocked,
//         valueRecipients: [{ name, type, address, split, isFee }], linkedNpub, episodes: [episode] }
// episode: { title, guid, enclosureUrl, enclosureType, enclosureLength, published (unix s), duration (s), summary,
//            link, imageUrl, season, episodeNumber, chaptersUrl, transcriptUrl, isBlocked }
import { decode } from "nostr-tools/nip19"
import { episodeId, feedGuid, showId } from "./podcast-id.js"
import { readXml } from "./podcast-xml.js"

/** Feeds bigger than this (characters) are refused rather than parsed. */
export const MAX_FEED_CHARS = 32 << 20

const NAMESPACES = {
  "http://www.itunes.com/dtds/podcast-1.0.dtd": "itunes",
  "https://podcastindex.org/namespace/1.0": "podcast",
  "http://podcastindex.org/namespace/1.0": "podcast",
  "https://github.com/Podcastindex-org/podcast-namespace/blob/main/docs/1.0.md": "podcast",
  "http://purl.org/rss/1.0/modules/content/": "content",
  "http://www.w3.org/2005/Atom": "atom",
  "http://search.yahoo.com/mrss/": "media",
}

/** "itunes:image", "podcast:guid", or a bare RSS name like "title". An undeclared prefix is trusted as written. */
export function elementKey(local, uri) {
  if (!uri) return local
  if (uri.startsWith("prefix:")) {
    const p = uri.slice(7)
    return p.toLowerCase() === "itunes" ? `itunes:${local}` : `${p}:${local}`
  }
  return `${NAMESPACES[uri] ?? "?"}:${local}`
}

/** `<itunes:duration>`: "3600", "3600.5", "62:03" or "1:02:03". -> seconds or null */
export function durationSeconds(s) {
  const t = String(s ?? "").trim()
  if (!t) return null
  const parts = t.split(":")
  if (parts.length > 3) return null
  let total = 0
  for (const p of parts) {
    if (!/^\d+(\.\d+)?$/.test(p.trim())) return null
    total = total * 60 + Number(p)
  }
  return Math.floor(total)
}

const MONTH = /\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b/i

/** RFC 822 `<pubDate>`, the common sloppy variants, and ISO 8601. -> unix seconds or null. The weekday is dropped:
 *  feeds get it wrong. A date with no 4-digit year and no month name is refused (Date.parse("1") is 2001). */
export function feedDate(s) {
  const t = String(s ?? "").trim()
  if (!t) return null
  const iso = /^\d{4}-\d{2}-\d{2}/.test(t)
  if (!iso && !(MONTH.test(t) && /\b\d{4}\b/.test(t))) return null
  const bare = iso ? t : t.replace(/^[A-Za-z]{3,9},\s*/, "").replace(/\s+/g, " ")
  const ms = Date.parse(bare)
  return Number.isFinite(ms) ? Math.floor(ms / 1000) : null
}

export const yes = s => ["yes", "true"].includes(String(s ?? "").trim().toLowerCase())
const clean = s => { const t = String(s ?? "").trim(); return t || null }
const int = s => { const t = String(s ?? "").trim(); return /^-?\d+$/.test(t) ? Number(t) : null }

// ---- The npub a feed names for its podcaster

const NPUB = /npub1[02-9ac-hj-np-z]{58}/gi

/** The first well-formed npub in text, lowercased, checksum checked. */
export function firstNpub(text) {
  for (const m of String(text ?? "").matchAll(NPUB)) {
    const s = m[0].toLowerCase()
    try { if (decode(s).type === "npub") return s } catch {}
  }
  return null
}

/** No standard settles this yet (design §2), so read these in order and stop at the first hit:
 *  1. `<podcast:socialInteract protocol="nostr" accountId|uri=…>` on the channel
 *  2. a `<podcast:person href>` that is a `nostr:npub…` or `njump.me/npub…` link
 *  3. an `npub1…` in `<itunes:owner>` or the channel description
 *  Anyone can put any npub in their own feed, so this is a claim the feed makes ("linked by the feed"), never verified. */
export function linkedNpub({ socialInteract = [], personHrefs = [], ownerText = "", description = null }) {
  for (const s of socialInteract) { const n = firstNpub(s); if (n) return n }
  for (const h of personHrefs) {
    const l = h.toLowerCase()
    if (!l.startsWith("nostr:") && !l.includes("njump.me/")) continue
    const n = firstNpub(h)
    if (n) return n
  }
  return firstNpub(ownerText) ?? firstNpub(description)
}

// ---- The parser

const emptyEpisode = () => ({
  title: "", guid: null, enclosureUrl: null, enclosureType: null, enclosureLength: null, published: null,
  duration: null, summary: null, link: null, imageUrl: null, season: null, episodeNumber: null, chaptersUrl: null,
  transcriptUrl: null, isBlocked: false,
})

/** Null when the text is too big, not XML, or has no `<channel>`. A feed cut off near the end keeps what was read,
 *  as long as the channel's title was. */
export function parseFeed(xml, feedUrl = null) {
  if (typeof xml !== "string" || xml.length > MAX_FEED_CHARS) return null
  const feed = {
    feedUrl: feedUrl ?? null, title: "", author: null, summary: null, link: null, imageUrl: null, language: null,
    medium: null, license: null, declaredGuid: null, isBlocked: false, valueRecipients: [], linkedNpub: null, episodes: [],
  }
  const stack = []
  const social = [], persons = [], owner = []
  let sawChannel = false, text = "", item = null, blockId = null, feedSummaryAlt = null, itemSummaryAlt = null
  const finished = readXml(xml, {
    start(local, uri, a) {
      const k = elementKey(local, uri)
      stack.push(k)
      text = ""
      if (k === "channel") sawChannel = true
      else if (k === "item") item = emptyEpisode()
      else if (k === "enclosure") {
        if (item && item.enclosureUrl == null) {
          item.enclosureUrl = clean(a.url)
          item.enclosureType = clean(a.type)
          const len = int(a.length)
          item.enclosureLength = len > 0 ? len : null
        }
      } else if (k === "itunes:image") {
        if (item) item.imageUrl ??= clean(a.href)
        else feed.imageUrl = clean(a.href) ?? feed.imageUrl
      } else if (k === "podcast:chapters") { if (item) item.chaptersUrl ??= clean(a.url) }
      else if (k === "podcast:transcript") { if (item) item.transcriptUrl ??= clean(a.url) }
      else if (k === "podcast:block") blockId = clean(a.id)
      else if (k === "podcast:valueRecipient") {
        if (!item && stack.includes("podcast:value") && clean(a.type) && clean(a.address)) {
          feed.valueRecipients.push({ name: clean(a.name), type: clean(a.type), address: clean(a.address), split: int(a.split) ?? 0, isFee: yes(a.fee) })
        }
      } else if (k === "podcast:socialInteract") {
        if (!item && String(a.protocol ?? "").toLowerCase() === "nostr") for (const v of [a.accountId, a.uri]) { if (clean(v)) social.push(clean(v)) }
      } else if (k === "podcast:person") { if (!item && clean(a.href)) persons.push(clean(a.href)) }
    },
    text(s) { text += s },
    end(_l, _u, unclosed) {
      const k = stack.pop()
      const v = text.trim()
      text = ""
      const parent = stack[stack.length - 1]
      if (stack.includes("itunes:owner") && v) owner.push(v)
      if (item) {
        if (k === "item") {
          item.summary ??= itemSummaryAlt
          itemSummaryAlt = null
          if (!unclosed && (item.title || item.enclosureUrl)) feed.episodes.push(item) // a half item at a cut is dropped
          item = null
        } else if (k === "title") { if (!item.title) item.title = v }
        else if (k === "guid") item.guid = v || null
        else if (k === "link") item.link = clean(v)
        else if (k === "description") item.summary = clean(v) ?? item.summary
        else if (k === "itunes:summary" || k === "content:encoded") itemSummaryAlt ??= clean(v)
        else if (k === "pubDate") item.published = feedDate(v)
        else if (k === "itunes:duration") item.duration = durationSeconds(v)
        else if (k === "itunes:season" || k === "podcast:season") item.season ??= int(v)
        else if (k === "itunes:episode" || k === "podcast:episode") item.episodeNumber ??= int(v)
        else if (k === "itunes:block") item.isBlocked = yes(v)
        return
      }
      if (k === "channel") feed.summary ??= feedSummaryAlt
      else if (k === "title" && parent === "channel") feed.title = v
      else if (k === "link" && parent === "channel") feed.link = clean(v)
      else if (k === "url" && parent === "image") feed.imageUrl ??= clean(v)
      else if (k === "description" && parent === "channel") feed.summary = clean(v)
      else if (k === "itunes:summary" && parent === "channel") feedSummaryAlt = clean(v)
      else if (k === "itunes:author" && parent === "channel") feed.author = clean(v)
      else if (k === "language" && parent === "channel") feed.language = clean(v)
      else if (k === "podcast:guid") feed.declaredGuid = clean(v)
      else if (k === "podcast:medium") feed.medium = clean(v)?.toLowerCase() ?? null
      else if (k === "podcast:license") feed.license = clean(v)
      else if (k === "itunes:block" && parent === "channel") { if (yes(v)) feed.isBlocked = true }
      else if (k === "podcast:block") {
        // Only an unbounded block names us; a slugged one names another service.
        if (blockId == null && yes(v)) feed.isBlocked = true
        blockId = null
      }
    },
  })
  if (!sawChannel || (!finished && !feed.title)) return null
  feed.linkedNpub = linkedNpub({ socialInteract: social, personHrefs: persons, ownerText: owner.join(" "), description: feed.summary })
  feed.guid = feed.declaredGuid || (feed.feedUrl ? feedGuid(feed.feedUrl) : null)
  return feed
}

/** The show's NIP-73 ID, when it has a GUID. */
export const feedId = feed => (feed?.guid ? showId(feed.guid) : null)

/** The episode's NIP-73 ID. No `<guid>`: it can play but has nothing to comment on. */
export const episodePodcastId = ep => (ep?.guid ? episodeId(ep.guid) : null)

/** The enclosure URL when it is http(s). */
export function episodeAudioUrl(ep) {
  try {
    const u = new URL(ep?.enclosureUrl ?? "")
    return u.protocol === "https:" || u.protocol === "http:" ? ep.enclosureUrl : null
  } catch { return null }
}

/** A stable key for an episode: its guid, else its enclosure, else its title. */
export const episodeKey = ep => ep.guid || ep.enclosureUrl || ep.title

/** Episodes a listener can open: with an http(s) enclosure, not blocked one by one. Newest first. */
export function playableEpisodes(feed) {
  return (feed?.episodes ?? [])
    .filter(e => !e.isBlocked && episodeAudioUrl(e))
    .map((e, i) => [e, i])
    .sort(([a, i], [b, j]) => (b.published ?? -Infinity) - (a.published ?? -Infinity) || i - j)
    .map(([e]) => e)
}
