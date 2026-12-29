// Fetches one show for the Podcasts tab (Audio plan B6; iPhone PodcastFeedLoader.swift + PodcastNostrShowLoader,
// Android PodcastFeedLoader.kt + PodcastNostrShowLoader.kt): an RSS feed straight from its host, or a Nostr show's own
// events. Held in memory for half an hour; one fetch in flight per show serves every row and page asking.
//
// No proxy (plan §8): the browser may read a feed only when its host sends CORS headers, and only over https from an
// https page. A feed that can't be read for either reason is "web": the page says plainly that this show can't load
// on the web. Episodes play straight from their enclosure (an <audio> element needs no CORS), so a feed that loads
// plays; Blossom-native (Nostr) shows always do.
import { meshAway } from "../../net/mesh-host.js"
import { pool, uniq } from "../../net/pool.js"
import { parseFeed, MAX_FEED_CHARS } from "./podcast-feed.js"
import { KIND, nostrEpisode } from "./podcast-discovery-index.js"
import { hostClaims, namedHosts, newestPerGuid, OWNER_LIST_KINDS, ownerLists } from "./podcast-host-claims.js"
import { feedKey } from "./podcast-subscriptions.js"
import { httpUrl } from "./podcast-spam.js"

export const KEEP_FOR_MS = 30 * 60_000
const TIMEOUT_MS = 20_000

/** Why a show didn't load, in words for the page. "web" is the CORS / plain-http case. */
export const LOAD_ERRORS = {
  web: "This show can't load on the web. Its host doesn't let browsers read the feed. Open it in the Nostr Vault app, or in another podcast app.",
  link: "That isn't a web link.",
  notFeed: "That link isn't a podcast feed.",
  tooBig: "This feed is too big to read.",
  offline: "You're offline.",
  status: code => `The show's server answered ${code}.`,
}

// key -> { state: "loading" | "loaded" | "failed", feed?, show?, error?, at }
const held = new Map()
const inFlight = new Map()
const listeners = new Set()
export const onShows = cb => { listeners.add(cb); return () => listeners.delete(cb) }
const put = (key, value) => { held.set(key, value); for (const cb of listeners) cb(key) }

export const showKey = ref => (ref.type === "feed" ? `url:${feedKey(ref.url)}` : `p:${ref.pubkey}`)
export const showState = ref => held.get(showKey(ref)) ?? null

/** The URL the browser may ask for: an http feed from an https page is tried over https (mixed content is blocked). */
export function fetchableUrl(url, pageProtocol = globalThis.location?.protocol) {
  const u = httpUrl(url)
  if (!u || meshAway(u)) return null
  return pageProtocol === "https:" && /^http:/i.test(u) ? "https:" + u.slice(5) : u
}

/** One feed, read and parsed. `fetchImpl`/`online` are for tests. -> { feed } | { error } */
export async function fetchFeed(url, { fetchImpl = globalThis.fetch, online = globalThis.navigator?.onLine !== false, pageProtocol } = {}) {
  const target = fetchableUrl(url, pageProtocol)
  if (!target) return { error: LOAD_ERRORS.link }
  let res
  try {
    res = await fetchImpl(target, {
      mode: "cors", credentials: "omit", redirect: "follow", signal: AbortSignal.timeout?.(TIMEOUT_MS),
      headers: { Accept: "application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5" },
    })
  } catch {
    // A CORS refusal and an unreachable host look the same to a page; online, it is almost always CORS.
    return { error: online ? LOAD_ERRORS.web : LOAD_ERRORS.offline }
  }
  if (!res.ok) return { error: LOAD_ERRORS.status(res.status) }
  if (Number(res.headers?.get?.("content-length")) > MAX_FEED_CHARS) return { error: LOAD_ERRORS.tooBig }
  const text = await res.text().catch(() => null)
  if (text == null) return { error: LOAD_ERRORS.web }
  if (text.length > MAX_FEED_CHARS) return { error: LOAD_ERRORS.tooBig }
  const feed = parseFeed(text, url)
  return feed ? { feed } : { error: LOAD_ERRORS.notFeed }
}

/** A Nostr show from its own events: the newest 10154, its 54s (newest per item guid) and podstr 30054s (newest per d)
 *  with audio. Hosts are split by their own 10064/10164 in `events` (podcast-host-claims.js): `hosts` are verified,
 *  `claimedHosts` only named by the show.
 *  -> { pubkey, title, summary, imageUrl, website, hosts, claimedHosts, episodes } */
export function nostrShowFrom(pubkey, events) {
  const pk = String(pubkey).toLowerCase()
  const mine = (events ?? []).filter(e => e?.pubkey?.toLowerCase() === pk)
  const newest = list => list.reduce((a, e) => (!a || e.created_at > a.created_at || (e.created_at === a.created_at && e.id < a.id) ? e : a), null)
  const meta = newest(mine.filter(e => e.kind === KIND.nativeShow))
  const podstr = new Map()
  for (const e of mine.filter(e => e.kind === KIND.podstrEpisode)) {
    const d = (e.tags ?? []).find(t => t[0] === "d")?.[1] ?? ""
    podstr.set(d, newest([podstr.get(d), e].filter(Boolean)))
  }
  const seen = new Set()
  const episodes = [...newestPerGuid(mine.filter(e => e.kind === KIND.nativeEpisode)), ...podstr.values()]
    .filter(e => !seen.has(e.id) && seen.add(e.id))
    .map(nostrEpisode).filter(Boolean).sort((a, b) => b.published - a.published)
  const v = name => (meta?.tags ?? []).find(t => t[0] === name && t[1])?.[1] ?? null
  const { hosts, claimed } = hostClaims(meta, ownerLists(events))
  return {
    pubkey: pk, title: v("title") ?? v("name"), summary: v("description") ?? (meta?.content || null),
    imageUrl: httpUrl(v("image")), website: httpUrl(v("website")), hosts, claimedHosts: claimed, episodes,
  }
}

/** The show's newest 10154 among `events`, or null. */
function nostrMeta(pubkey, events) {
  const pk = String(pubkey).toLowerCase()
  return (events ?? []).filter(e => e?.kind === KIND.nativeShow && e.pubkey?.toLowerCase() === pk)
    .reduce((a, e) => (!a || e.created_at > a.created_at || (e.created_at === a.created_at && e.id < a.id) ? e : a), null)
}

/** Loads a show unless a fresh copy is held (`force` always). A failed refresh keeps the copy already held.
 *  `relays`: for a Nostr show, your read relays and its write relays. -> the held state */
export function loadShow(ref, { force = false, relays = [], fetchImpl, query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const key = showKey(ref)
  if (inFlight.has(key)) return inFlight.get(key)
  const had = held.get(key)
  if (!force && had?.state === "loaded" && Date.now() - had.at < KEEP_FOR_MS) return Promise.resolve(had)
  if (!had || force) put(key, { ...(had ?? {}), state: had?.state === "loaded" ? "loaded" : "loading", at: had?.at ?? 0 })
  const run = (async () => {
    let next
    if (ref.type === "feed") {
      const r = await fetchFeed(ref.url, { fetchImpl })
      next = r.feed ? { state: "loaded", feed: r.feed, at: Date.now() } : { state: "failed", error: r.error, at: Date.now() }
    } else {
      const ask = filter => Promise.resolve(query(uniq(relays), filter, { maxWait: 8000 })).catch(() => [])
      const evs = await ask({ kinds: [KIND.nativeShow, KIND.nativeEpisode, KIND.podstrEpisode], authors: [ref.pubkey], limit: 300 })
      const meta = nostrMeta(ref.pubkey, evs)
      const hosts = meta ? namedHosts(meta) : []
      const lists = hosts.length ? await ask({ kinds: [...OWNER_LIST_KINDS], authors: hosts, limit: hosts.length * 2 }) : []
      const show = nostrShowFrom(ref.pubkey, [...evs, ...(lists ?? [])])
      next = show.title || show.episodes.length ? { state: "loaded", show, at: Date.now() } : { state: "failed", error: "Nothing from this show came back from your relays.", at: Date.now() }
    }
    if (next.state === "failed" && had?.state === "loaded") next = had
    put(key, next)
    return next
  })().finally(() => inFlight.delete(key))
  inFlight.set(key, run)
  return run
}

/** For tests: forget everything held. */
export const forgetShows = () => { held.clear(); inFlight.clear() }
