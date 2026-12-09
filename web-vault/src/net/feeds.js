// The Feed's picker: Following (Haven /feed, see sync.js), Discover (your extended network's notes, net/discover.js), Global (recent notes from the user's read relays),
// Hashtag (`#t` notes), Popular (net/popular.js), Catch Up (each follow's latest post, net/catchup.js), Underrated (net/underrated.js) and Media (Following's image and video notes, net/media.js). Discover, Global and Hashtag notes are strangers': they are held in memory only and never written
// to Haven /feed, which is the Following feed's store. Their names and pictures, and the quotes and @names inside
// their notes, stay in memory too: FeedScreen passes `memoryOnly` to their cards and `save: false` to fetchProfiles.
import { pool, uniq, PROFILE_RELAYS } from "./pool.js"
import { followCounts, screenTopic, strangersFirst } from "./topic-filter.js"
import { FEED_KINDS } from "./sync.js"
import { filterGlobal, trustShows, everyoneOn, everyoneShows } from "./global-trust.js"
import { trustedFilters } from "../readers/trust.js"
import { starredIds, defaultStars } from "./feed-stars.js"

// The iPhone's FeedMode order (Services/FeedServiceTypes.swift FeedMode). Readers (src/readers) take their place in it.
export const FEED_ORDER = ["following", "byperson", "discovery", "global", "hashtag", "popular", "catchup", "underrated", "media", "relays", "reels", "articles", "recipes",
  "marketplace", "live", "polls", "music"]
export const FEEDS = [
  { id: "following", label: "Following" },
  { id: "discovery", label: "Discover" },
  { id: "global", label: "Global" },
  { id: "hashtag", label: "Hashtags" },
  { id: "popular", label: "Popular" },
  { id: "catchup", label: "Catch Up" },
  { id: "underrated", label: "Underrated" },
  { id: "media", label: "Media" },
  // The Relays feed (net/relays-feed.js): notes from only the relays picked on this browser, `relays` on the choice.
  { id: "relays", label: "Relays" },
]
/** The picker's feeds: these, plus each reader's { id, label }, in the iPhone's order. */
export function feedList(readers = []) {
  const all = [...FEEDS, ...readers.map(r => ({ id: r.id, label: r.label }))]
  const at = id => { const i = FEED_ORDER.indexOf(id); return i < 0 ? FEED_ORDER.length : i }
  return all.sort((a, b) => at(a.id) - at(b.id))
}
// Edit Feeds (iPhone FeedMenuEditor, Models/FeedLayoutMode.swift FeedMenuOrder): the picker's order and its starred
// feeds (net/feed-stars.js, at most six; the rest are under More feeds), saved on this browser. `hidden` is the
// pre-star menu's, read only to keep such a user's first six. Following is the home feed, so it is always starred.
const MENU_KEY = "nv-feed-menu"
export const PINNED_FEED = "following"

/** `stored` ids in their saved order, dropping ones no longer offered; a feed the saved order doesn't know (added in a
 *  later version) goes in after the feed that comes before it by default, as FeedMenuOrder.ordered does. */
export function menuOrder(stored, defaults) {
  const out = [...new Set(stored)].filter(id => defaults.includes(id))
  defaults.forEach((id, i) => {
    if (out.includes(id)) return
    const before = defaults.slice(0, i).findLast(d => out.includes(d))
    out.splice(before ? out.indexOf(before) + 1 : 0, 0, id)
  })
  return out
}

/** The saved { order, hidden, starred }: lists of feed ids, empty when nothing (or junk) is saved; `starred` is null
 *  when the stars were never saved (feed-stars.js starredIds then works them out). */
export function loadMenu(storage = globalThis.localStorage) {
  const none = { order: [], hidden: [], starred: null }
  try {
    const m = JSON.parse(storage?.getItem(MENU_KEY) ?? "null")
    const ids = v => (Array.isArray(v) ? v.filter(x => typeof x === "string") : [])
    return m && typeof m === "object" ? { order: ids(m.order), hidden: ids(m.hidden), starred: Array.isArray(m.starred) ? ids(m.starred) : null } : none
  } catch { return none }
}

/** Saves the menu; the default order with the default stars is saved as nothing, so later feeds keep their default
 *  place. Otherwise the stars are written out, which retires an old `hidden`. */
export function saveMenu(menu, feeds, storage = globalThis.localStorage) {
  const defaults = feeds.map(f => f.id)
  const ordered = menuOrder(menu.order ?? [], defaults)
  const same = ordered.every((id, i) => id === defaults[i])
  const m = { order: same ? [] : ordered, hidden: menu.hidden ?? [], starred: menu.starred ?? null }
  if (same && defaultStars(feeds, m)) return storage?.removeItem(MENU_KEY)
  storage?.setItem(MENU_KEY, JSON.stringify({ order: m.order, starred: starredIds(feeds, m) }))
}

/** Every feed in the menu's order, each with `shown`: whether it is starred, so in the picker. */
export function menuFeeds(feeds, menu) {
  const byId = new Map(feeds.map(f => [f.id, f]))
  const starred = starredIds(feeds, menu)
  return menuOrder(menu.order ?? [], feeds.map(f => f.id)).map(id => ({ ...byId.get(id), shown: starred.includes(id) }))
}

/** Moves the item at `from` to `to` in a copy of `list`. */
export const moveItem = (list, from, to) => {
  const out = [...list]
  out.splice(to, 0, ...out.splice(from, 1))
  return out
}

/** The feeds the picker lists: the starred ones (six at most), in the menu's order. */
export const visibleFeeds = (feeds, menu) => menuFeeds(feeds, menu).filter(f => f.shown).map(({ shown, ...f }) => f)

/** Following and Media are read from Haven /feed; the others are held in memory (Catch Up's are follows' notes, but
 *  it is one picked page, read like Popular's). */
export const fromHaven = mode => mode === "following" || mode === "media"

// Media's Following / Global choice, as on the iPhone (FeedService.mediaFeedMode, FeedView+Toolbar.swift): Following is
// the follows' notes from Haven /feed; Global is Global's notes (trust-screened, held in memory), as a grid. Kept on
// this browser apart from the picked feed, so picking Media again opens the same one.
const SCOPE_KEY = "nv-media-scope"
export const loadMediaScope = (storage = globalThis.localStorage) => (storage?.getItem(SCOPE_KEY) === "global" ? "global" : "following")
export const saveMediaScope = (scope, storage = globalThis.localStorage) => storage?.setItem(SCOPE_KEY, scope === "global" ? "global" : "following")
/** The choice with Media's scope filled in (the saved one when it has none); other feeds as they are. */
export const withScope = (choice, storage = globalThis.localStorage) => {
  const c = choice.mode === "media" ? { ...choice, scope: choice.scope === "global" || choice.scope === "following" ? choice.scope : loadMediaScope(storage) } : choice
  // Global's Everyone shield (global-trust.js), when the choice doesn't say: the one kept on this browser.
  return globalLike(c) && typeof c.everyone !== "boolean" && everyoneOn(storage) ? { ...c, everyone: true } : c
}
/** Whether a choice is read from Haven /feed: Following, and Media on Following. */
export const readsHaven = choice => choice.mode === "following" || (choice.mode === "media" && choice.scope !== "global")
/** Global, and Media on Global: read from everyone, kept to the web of trust (global-trust.js). */
export const globalLike = choice => choice.mode === "global" || (choice.mode === "media" && choice.scope === "global")
/** The stranger feeds read through your web of trust: Global, and Hashtag and Relay like it (only notes by people in
 *  your web, global-trust.js trustShows; Logen 2026-11-04, reposts on the reposter since 2026-11-11). They take `trust` and show nothing without it. The Relays feed
 *  too (Logen 2026-12-08 15:48Z, thread 6c1f5710: "2. yes", filter it by your web of trust). */
export const trustScoped = choice => (globalLike(choice) && !choice.everyone) || choice.mode === "hashtag" || choice.mode === "relay" || choice.mode === "relays"
const KEY = "nv-feed"

/** The last feed picked on this browser: { mode, tag }. Following when nothing (or nothing valid) is saved. */
export function loadChoice(storage = globalThis.localStorage, feeds = FEEDS) {
  try {
    const c = JSON.parse(storage?.getItem(KEY) ?? "null")
    const mode = feeds.some(f => f.id === c?.mode) ? c.mode : "following"
    return { mode, tag: normalizeTag(c?.tag) }
  } catch { return { mode: "following", tag: "" } }
}

export function saveChoice(choice, storage = globalThis.localStorage) {
  storage?.setItem(KEY, JSON.stringify({ mode: choice.mode, tag: normalizeTag(choice.tag) }))
}

/** What the hashtag box holds, as a `#t` value: no leading #, lowercased (clients tag lowercase), one word. */
export function normalizeTag(text) {
  const t = String(text ?? "").trim().replace(/^#+/, "").toLowerCase()
  return t && !/\s/.test(t) ? t : ""
}

/** The feed a #tag link asks for ("#/feed?tag=bitcoin", NoteText), or null when the address names no tag. */
export function tagChoice(hash = "") {
  const i = hash.indexOf("?")
  const tag = normalizeTag(new URLSearchParams(i < 0 ? "" : hash.slice(i + 1)).get("tag"))
  return tag ? { mode: "hashtag", tag } : null
}

// Two feeds that are not in the picker, opened from a link (the desktop rail's favourites, desktop/rail/rail-favs.js):
// one relay's notes ("relay", `relay` its address) and a people list's notes ("list", `list` its address
// "<kind>:<author>:<d>", kind 30000 or 39089 as docs/SPACE_LAYOUT.md's list pin, with
// `authors` once the list is read, net/list-feed.js). Both are strangers' notes, held in memory like Global's.
export const LINK_PARAMS = ["tag", "feed", "relay", "list", "feeds"] // feeds=more: feed-stars.js moreFeedsLink
const HEX = /^[0-9a-f]{64}$/

/** The relay address in "?relay=", kept as typed when it is ws(s)://; "" otherwise. */
const relayParam = v => (/^wss?:\/\/[^\s/]+/i.test(String(v ?? "").trim()) ? String(v).trim().replace(/\/+$/, "") : "")

/**
 * The feed an address asks for: "?tag=" a hashtag (tagChoice), "?feed=<id>" a picker feed by its id (one of `feedIds`),
 * "?relay=<wss://…>" a relay's notes, "?list=<kind>:<author>:<d>" a people list's. null when it asks for none.
 */
export function linkChoice(hash = "", feedIds = FEEDS.map(f => f.id)) {
  const t = tagChoice(hash)
  if (t) return t
  const i = hash.indexOf("?")
  const q = new URLSearchParams(i < 0 ? "" : hash.slice(i + 1))
  const feed = q.get("feed")
  if (feed && feedIds.includes(feed)) return { mode: feed, tag: "" }
  const relay = relayParam(q.get("relay"))
  if (relay) return { mode: "relay", tag: "", relay, label: relay.replace(/^wss?:\/\//, "").replace(/^relay\./, "") }
  const list = q.get("list") ?? ""
  const k = list.indexOf(":"), j = list.indexOf(":", k + 1)
  if (k > 0 && j > k && (list.slice(0, k) === "30000" || list.slice(0, k) === "39089") && HEX.test(list.slice(k + 1, j)) && list.length > j + 1)
    return { mode: "list", tag: "", list, authors: null, label: list.slice(j + 1) }
  return null
}

/** The relays a stranger feed is read from: the Relays feed's picked set and nothing else (none picked: none), a relay
 *  feed's own relay, else the user's read relays. */
export const feedRelays = (choice, relays) => (choice.mode === "relays" ? choice.relays ?? []
  : choice.mode === "relay" && choice.relay ? [choice.relay] : relays)

/** The relay filter for a stranger feed, or null when there is nothing to ask for (Hashtag with no tag). */
export function feedFilter({ mode, tag, scope }, { limit = 100, until } = {}) {
  const page = { limit, ...(until ? { until } : {}) }
  if (mode === "global" || (mode === "media" && scope === "global")) return { kinds: FEED_KINDS, ...page }
  if (mode === "hashtag") return tag ? { kinds: [1], "#t": [tag], ...page } : null
  if (mode === "relay" || mode === "relays") return { kinds: FEED_KINDS, ...page }
  return null
}

/** The filters for a list feed's page: its people's notes, in REQs of 250. None until the list is read. */
const listFilters = (choice, page = {}) => {
  const out = [], a = choice.authors ?? []
  for (let i = 0; i < a.length; i += 250) out.push({ kinds: FEED_KINDS, authors: a.slice(i, i + 250), ...page })
  return out
}

/** One page of a stranger feed from the network, newest first, once each. Nothing is stored. Global takes `trust`
 *  (readers/trust.js globalTrust): it asks once for trusted authors and once open, as the iPhone does, and keeps only
 *  what Global shows (global-trust.js); no trust shows nothing. `query` is for tests. */
export async function fetchStrangerFeed(choice, relays, { limit = 100, until, trust = null, screened = false, follows = [], query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const page = { limit, ...(until ? { until } : {}) }
  const filter = choice.mode === "list" ? listFilters(choice, page)[0] : feedFilter(choice, { limit, until })
  if (!filter) return []
  if (screened && choice.mode === "hashtag") return screenedHashtag(filter, relays, { trust, follows, query })
  const global = globalLike(choice), scoped = trustScoped(choice)
  if (scoped && !trust?.size) return []
  const filters = scoped ? trustedFilters(filter, trust) : choice.mode === "list" ? listFilters(choice, page) : [filter]
  const evs = (await Promise.all(filters.map(f => query(uniq(feedRelays(choice, relays)), f, { maxWait: 8000 })))).flat()
  const byId = new Map()
  for (const ev of evs) if (ev?.id && filter.kinds.includes(ev.kind) && !byId.has(ev.id)) byId.set(ev.id, ev)
  const notes = [...byId.values()].sort((a, b) => b.created_at - a.created_at)
  // A list read in several REQs can bring back more than a page: keep the newest page.
  return global ? (choice.everyone ? notes.filter(everyoneShows) : filterGlobal(notes, trust)) : scoped ? notes.filter(n => trustShows(n, trust)) : choice.mode === "list" ? notes.slice(0, limit) : notes
}

/**
 * A hashtag page for an account still under the Everyone lock (global-trust.js everyoneLocked: fewer than 5 follows),
 * which has too small a web to read the tag through, and no way to open it either: the new-user loop (RESEARCH/
 * NV_NEW_USER_HASHTAG_LOOP_2026_11_05.md, Logen 2026-11-05). The tag is asked open, as the iPhone's screened path does:
 * your web's notes as they are, everyone else's through the topic filter (topic-filter.js: no bots, farms, stuffing,
 * adult tags or app posts). While the account is still finding its first 5, the people it doesn't follow stay on top
 * and the ones it follows come below, at most PER_AUTHOR posts each (topic-filter.js strangersFirst, Logen go
 * ee12548d): a follow's backlog used to bury the strangers the next follow has to come from.
 */
async function screenedHashtag(filter, relays, { trust, follows, query }) {
  const evs = await query(uniq(relays), filter, { maxWait: 8000 }).catch(() => [])
  const byId = new Map()
  for (const ev of evs) if (ev?.id && ev.kind === 1 && !byId.has(ev.id)) byId.set(ev.id, ev)
  const notes = [...byId.values()].sort((a, b) => b.created_at - a.created_at)
  const mine = new Set(follows)
  const followed = notes.filter(n => mine.has(n.pubkey))
  const web = notes.filter(n => !mine.has(n.pubkey) && trust?.size && trustShows(n, trust))
  const rest = notes.filter(n => !mine.has(n.pubkey) && !web.includes(n))
  const counts = rest.length ? await followCounts(rest.map(n => n.pubkey), uniq([...PROFILE_RELAYS, ...relays]), query) : new Map()
  return strangersFirst({ strangers: [...web, ...screenTopic(rest, counts)], followed })
}

/** What a stranger feed keeps open for its New posts pill (net/feed-live.js watchLive), or [] when nothing can come:
 *  Global as its pages ask (trusted authors, then open; `trust` needed), Hashtag's tag, Discover's `network` in REQs of
 *  250. Popular is a ranked page, not a stream, so it has none. */
export function liveFilters(choice, { trust = null, network = null } = {}) {
  if (globalLike(choice)) return choice.everyone ? [{ kinds: FEED_KINDS }] : trust?.size ? trustedFilters({ kinds: FEED_KINDS }, trust) : []
  if (choice.mode === "hashtag") return choice.tag && trust?.size ? trustedFilters({ kinds: [1], "#t": [choice.tag] }, trust) : []
  if (choice.mode === "relay") return choice.relay && trust?.size ? trustedFilters({ kinds: FEED_KINDS }, trust) : []
  if (choice.mode === "relays") return choice.relays?.length && trust?.size ? trustedFilters({ kinds: FEED_KINDS }, trust) : []
  if (choice.mode === "list") return listFilters(choice)
  if (choice.mode === "discovery") {
    const out = []
    for (let i = 0; i < (network?.length ?? 0); i += 250) out.push({ kinds: FEED_KINDS, authors: network.slice(i, i + 250) })
    return out
  }
  return []
}

/** Whether a note that came in live belongs on a stranger feed: Global keeps what its pages keep (global-trust.js),
 *  Discover only its network's, Hashtag a kind 1 with the tag. */
export function liveKeeps(choice, ev, { trust = null, network = null } = {}) {
  if (globalLike(choice)) return FEED_KINDS.includes(ev.kind) && (choice.everyone ? everyoneShows(ev) : !!trust && filterGlobal([ev], trust).length === 1)
  if (choice.mode === "hashtag") return ev.kind === 1 && (ev.tags ?? []).some(t => t[0] === "t" && String(t[1]).toLowerCase() === choice.tag) && trustShows(ev, trust)
  if (choice.mode === "discovery") return FEED_KINDS.includes(ev.kind) && !!network?.includes(ev.pubkey)
  if (choice.mode === "relay") return FEED_KINDS.includes(ev.kind) && trustShows(ev, trust)
  if (choice.mode === "relays") return FEED_KINDS.includes(ev.kind) && trustShows(ev, trust)
  if (choice.mode === "list") return FEED_KINDS.includes(ev.kind) && !!choice.authors?.includes(ev.pubkey)
  return false
}

/** Add a page to what is shown, dropping notes already there. */
export function mergePage(have, more) {
  const ids = new Set(have.map(e => e.id))
  return [...have, ...more.filter(e => !ids.has(e.id))]
}

/** A status setter for work starting now: it goes quiet once `seq` (FeedScreen's feed counter) moves on, so a
 *  Following sync or a Global page still running after a switch can't write onto the next feed's status line. */
export function statusGate(seq, set) {
  const n = seq.current
  return text => { if (n === seq.current) set(text) }
}

/** Everyone a page of notes shows: authors, and the author inside each repost (a bare repost names them in its p tag). */
export function noteAuthors(notes) {
  return notes.flatMap(n => {
    if (n.kind !== 6 && n.kind !== 16) return [n.pubkey]
    let inner
    try { inner = JSON.parse(n.content)?.pubkey } catch {}
    return [n.pubkey, inner ?? (n.tags ?? []).find(t => t[0] === "p")?.[1]]
  }).filter(pk => /^[0-9a-f]{64}$/.test(pk ?? ""))
}

// Stranger feeds already loaded this session, by feed, so switching back shows them at once. Memory only.
const held = new Map()
export const feedKey = ({ mode, tag, scope, relay, relays, list, authors, everyone }) => mode === "relays" ? `relays:${[...(relays ?? [])].sort().join(",")}` : (mode === "hashtag" ? `hashtag:${tag}` : mode === "media" && scope === "global" ? `media:global${everyone ? ":everyone" : ""}`
  : mode === "global" && everyone ? "global:everyone"
  : mode === "relay" ? `relay:${relay}` : mode === "list" ? `list:${list}:${authors ? authors.length : "?"}` : mode)
export const heldNotes = choice => held.get(feedKey(choice)) ?? null
export const holdNotes = (choice, notes) => { held.set(feedKey(choice), notes) }
