// Boost bots and RSS-looking links (Audio plan B5; iPhone PodcastSpamFilter.swift, Android PodcastSpamFilter.kt).
// Most podcast talk on relays is bot output (design §6: in the newest 500 kind 1 notes on relay.fountain.fm,
// BoostMeBitch, BoostMeBuddy and Boostr_Bot wrote 185). The WoT gate removes most of it; this catches the ones a
// follow runs.

/** `client` tag names (lowercased, letters and digits only) treated as bots. The list Logen can edit. */
export const BOT_CLIENTS = new Set(["boostmebitch", "boostmebuddy", "boostrbot", "bullishboosts", "onlyboosts", "localbitcoiners"])

/** Hosts that only ever appear in junk `r` tags. */
export const JUNK_HOSTS = new Set(["example.com", "www.example.com", "localhost"])

const firstValue = (ev, name) => (ev?.tags ?? []).find(t => Array.isArray(t) && t[0] === name && t[1])?.[1] ?? null

/** Any client whose name says "boost" is a boost relay, not a person talking. */
export function isBotClient(client) {
  const key = String(client ?? "").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "")
  return BOT_CLIENTS.has(key) || key.includes("boost")
}

/** A GUID made of one repeated character (`ffff…`, `gggg…`) is a fake. */
export function isFakeGuid(guid) {
  const body = String(guid ?? "").toLowerCase().replace(/-/g, "")
  return body.length >= 8 && new Set(body).size <= 1
}

const urlOf = s => { try { return new URL(String(s ?? "").trim()) } catch { return null } }

export function isJunkUrl(s) {
  const host = urlOf(s)?.hostname?.toLowerCase()
  return !host || JUNK_HOSTS.has(host)
}

/** Whether a kind 1 note is bot output rather than a person's words. */
export function isSpamNote(ev) {
  const client = firstValue(ev, "client")
  if (client && isBotClient(client)) return true
  const rs = (ev?.tags ?? []).filter(t => Array.isArray(t) && t[0] === "r" && t.length >= 2).map(t => t[1])
  return rs.length > 0 && rs.every(isJunkUrl)
}

// ---- Links that look like a podcast's RSS feed. Only a hint: B6 fetches it and keeps it only if it reads.

const LINK = /https?:\/\/[^\s<>"')\]]+/gi
const FEED_NAMES = new Set(["rss", "feed", "rss.xml", "feed.xml", "podcast.xml", "podcast", "itunes.xml"])
const AUDIO_ENDS = [".mp3", ".m4a", ".mp4", ".ogg", ".opus", ".wav", ".aac"]

/** The URL as written minus its fragment when it looks like a feed, else null. */
export function feedUrl(s) {
  const raw = String(s ?? "").trim().replace(/[.,;:!?]+$/, "")
  const u = urlOf(raw)
  if (!u || (u.protocol !== "https:" && u.protocol !== "http:")) return null
  const host = u.hostname.toLowerCase()
  if (!host || JUNK_HOSTS.has(host)) return null
  const path = u.pathname.toLowerCase()
  const last = path.split("/").filter(Boolean).pop() ?? ""
  const looksLikeFeed = /^(feeds?|rss)\./.test(host) || FEED_NAMES.has(last) || last.endsWith(".rss") || last.endsWith(".xml") ||
    path.includes("/rss/") || path.includes("/feed/")
  // An episode file on a feed host is not the feed.
  if (!looksLikeFeed || AUDIO_ENDS.some(e => last.endsWith(e))) return null
  return raw.split("#")[0]
}

/** Feed-looking URLs in an event: its `r` tags, then links in its text. */
export function feedUrls(ev) {
  const out = []
  const add = s => { const u = feedUrl(s); if (u && !out.includes(u)) out.push(u) }
  for (const t of ev?.tags ?? []) if (Array.isArray(t) && t[0] === "r" && t.length >= 2) add(t[1])
  for (const m of String(ev?.content ?? "").matchAll(LINK)) add(m[0])
  return out
}

/** An http(s) URL with a host, as written (trimmed), else null. */
export function httpUrl(s) {
  const t = String(s ?? "").trim()
  const u = urlOf(t)
  return u && (u.protocol === "https:" || u.protocol === "http:") && u.hostname ? t : null
}
