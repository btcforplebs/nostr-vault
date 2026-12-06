// "Shows your follows and Hop 2 talk about", from Nostr events alone (Audio plan B5; iPhone PodcastDiscoveryIndex.swift,
// Android PodcastDiscoveryIndex.kt). Logen 2026-11-25: Nostr only, no directory, no fountain.fm page reads;
// 2026-12-01: follows plus Hop 2. Pure, so node tests load it.
//
// Events go in raw; every person is judged by the one WoT gate (net/web-gate.js) when the result is built, so a web
// change re-sorts without a refetch:
// - inside (you, follows, your web) counts as ring "web";
// - loose (one hop past your web) counts as ring "circle", and circle-only rows are rationed with capLoose;
// - outside and blocked count for nothing. A kind 1 note is judged as a note, so mutes hide it too.
//
// Sources, in the design's order: kind 10054 `url` items (RSS) and `p` items (NIP-F4 shows); NIP-F4 10154 + 54 and
// podstr 30054 (audio on Nostr); `r` tags and links that look like RSS; Fountain-style kind 1 notes with NIP-73 `i`
// tags, minus boost bots (podcast-spam.js).
//
// result: { feeds: [{ url, sources: Set("favorites" | "link"), people }],
//           shows: [{ pubkey, title, summary, imageUrl, website, hosts, claimedHosts, people, episodes: [nostrEpisode] }],
// hosts are the ones whose own 10064/10164 lists the show (podcast-host-claims.js); only they count toward the ring.
// claimedHosts are named by the show alone ("claims host").
//           mentions: [{ podcastId, showId, hint, people, noteIds }] }
// people: { pubkeys (lowercase, first-seen order), ring: "web" | "circle", latest (unix s) }
import { capLoose, judge, judgeNote, VERDICTS } from "../../net/web-gate.js"
import { durationSeconds, feedDate } from "./podcast-feed.js"
import { podcastIdsInTags, podcastValue } from "./podcast-id.js"
import { feedUrl, feedUrls, httpUrl, isFakeGuid, isSpamNote } from "./podcast-spam.js"
import { episodeKey, hostClaims, isOwnerList, keepOwnerList, namedHosts } from "./podcast-host-claims.js"

export const KIND = Object.freeze({ note: 1, nativeEpisode: 54, receipt: 9735, favorites: 10054, nativeShow: 10154, podstrEpisode: 30054 })
export const LIST_KINDS = [KIND.favorites, KIND.nativeShow, KIND.nativeEpisode, KIND.podstrEpisode]

const RANK = { circle: 0, web: 1 }
const HEX64 = /^[0-9a-f]{64}$/
const value = (ev, name) => (ev.tags ?? []).find(t => Array.isArray(t) && t[0] === name && t[1])?.[1] ?? null
const tagOf = (ev, name) => (ev.tags ?? []).find(t => Array.isArray(t) && t[0] === name && t[1]) ?? null
const better = (a, b) => (a == null ? b : b == null ? a : RANK[b] > RANK[a] ? b : a)

export const noPeople = () => ({ pubkeys: [], ring: "circle", latest: 0 })

/** One more person behind a row: each once, the best ring, the newest time. */
export function addPerson(people, pubkey, ring, at) {
  const key = String(pubkey).toLowerCase()
  const pubkeys = people.pubkeys.includes(key) ? people.pubkeys : [...people.pubkeys, key]
  return { pubkeys, ring: pubkeys.length === 1 ? ring : better(people.ring, ring), latest: Math.max(people.latest, at ?? 0) }
}

/** Raw events kept for the result: replaceable lists newest per author, podstr newest per author + d, the rest by id.
 *  Boost-bot notes and episodes with no audio tag are dropped here. Podcast zap receipts (9735) are kept for
 *  podcast-boosts.js. */
export function newIndex() {
  return { favorites: new Map(), showMeta: new Map(), podstr: new Map(), others: new Map(), ownerLists: new Map(), receipts: new Map() }
}

function keepNewest(map, key, ev) {
  const old = map.get(key)
  if (old && (old.created_at > ev.created_at || (old.created_at === ev.created_at && old.id <= ev.id))) return
  map.set(key, ev)
}

export function ingest(index, events) {
  for (const ev of events ?? []) {
    if (!ev || typeof ev.id !== "string" || typeof ev.pubkey !== "string" || !Array.isArray(ev.tags)) continue
    const author = ev.pubkey.toLowerCase()
    if (ev.kind === KIND.favorites) keepNewest(index.favorites, author, ev)
    else if (ev.kind === KIND.nativeShow) keepNewest(index.showMeta, author, ev)
    else if (ev.kind === KIND.podstrEpisode) { if (tagOf(ev, "audio")) keepNewest(index.podstr, `${author}:${value(ev, "d") ?? ""}`, ev) }
    else if (ev.kind === KIND.nativeEpisode) { if (tagOf(ev, "audio")) keepNewest(index.others, episodeKey(ev), ev) }
    else if (isOwnerList(ev.kind)) keepOwnerList(index.ownerLists, ev)
    else if (ev.kind === KIND.note) { if (!isSpamNote(ev)) index.others.set(ev.id, ev) }
    // Zap receipts are signed by the lightning service; podcast-boosts.js checks the booster's request inside.
    else if (ev.kind === KIND.receipt) index.receipts?.set(ev.id, ev)
  }
  return index
}

/** A NIP-F4 54 or podstr 30054 episode, or null with no http(s) audio.
 *  -> { eventId, kind, pubkey, title, summary, audioUrl, mimeType, byteSize, duration, published, imageUrl, podcastIds, dTag } */
export function nostrEpisode(ev) {
  const audio = tagOf(ev, "audio")
  const url = audio && httpUrl(audio[1])
  if (!url) return null
  const at = Number(value(ev, "published_at"))
  return {
    eventId: ev.id, kind: ev.kind, pubkey: ev.pubkey.toLowerCase(), title: value(ev, "title") ?? "",
    summary: value(ev, "description") ?? (ev.content || null), audioUrl: url, mimeType: audio[2] || null,
    byteSize: /^\d+$/.test(audio[3] ?? "") ? Number(audio[3]) : null, duration: durationSeconds(value(ev, "duration")),
    published: Number.isInteger(at) && at > 0 ? at : feedDate(value(ev, "pubdate")) ?? ev.created_at ?? 0,
    imageUrl: httpUrl(value(ev, "image")), podcastIds: podcastIdsInTags(ev.tags).map(x => x.id),
    dTag: ev.kind === KIND.podstrEpisode ? value(ev, "d") : null,
  }
}

/** Hosts a 10154 names with `p` tags, verified or not (podcast-host-claims.js hostClaims splits them). */
export const showHosts = namedHosts

/** Hosts a 10154 names whose own lists don't say yet (none, or none held): the hosts to ask relays about. */
export const hostsToCheck = index => [...new Set([...index.showMeta.values()].flatMap(namedHosts))].filter(pk => !index.ownerLists.has(pk))

/** Web rows first, then more people, then newest; circle-only rows rationed (web-gate.js capLoose). */
export function ranked(rows) {
  const sorted = [...rows].sort((a, b) => RANK[b.people.ring] - RANK[a.people.ring] || b.people.pubkeys.length - a.people.pubkeys.length || b.people.latest - a.people.latest)
  return capLoose(sorted, {
    verdict: r => (r.people.ring === "web" ? VERDICTS.inside : VERDICTS.loose),
    author: r => r.people.pubkeys[0] ?? "",
    isReply: () => false,
  })
}

const ringOf = v => (v === VERDICTS.inside ? "web" : v === VERDICTS.loose ? "circle" : null)

/** The rows, judged now by `gate` (web-gate.js gateWeb). */
export function discoveryResult(index, gate) {
  const memo = new Map()
  const ring = pk => {
    const key = String(pk ?? "").toLowerCase()
    if (!memo.has(key)) memo.set(key, ringOf(judge({ signer: key, related: [], muted: [], refs: [] }, gate, { reach: "webAndHop3" })))
    return memo.get(key)
  }
  const blocked = pk => gate.blocked.has(String(pk).toLowerCase()) && !gate.own.has(String(pk).toLowerCase())
  const feeds = new Map(), shows = new Map(), mentions = new Map()
  const show = pk => shows.get(pk) ?? { pubkey: pk, title: null, summary: null, imageUrl: null, website: null, hosts: [], claimedHosts: [], people: noPeople(), episodes: [] }
  const claims = new Map()
  const claimsOf = pk => { if (!claims.has(pk)) claims.set(pk, hostClaims(index.showMeta.get(pk), index.ownerLists)); return claims.get(pk) }
  const addFeed = (url, source, ev, r) => {
    const f = feeds.get(url) ?? { url, sources: new Set(), people: noPeople() }
    f.sources.add(source)
    feeds.set(url, { ...f, people: addPerson(f.people, ev.pubkey, r, ev.created_at) })
  }

  // 10054: RSS urls and NIP-F4 shows people chose.
  for (const ev of index.favorites.values()) {
    const r = ring(ev.pubkey)
    if (!r) continue
    for (const t of ev.tags) {
      if (!Array.isArray(t) || t.length < 2) continue
      if (t[0] === "url") { const u = feedUrl(t[1]) ?? httpUrl(t[1]); if (u) addFeed(u, "favorites", ev, r) }
      else if (t[0] === "p") {
        const pk = String(t[1]).toLowerCase()
        if (!HEX64.test(pk) || blocked(pk)) continue
        const s = show(pk)
        shows.set(pk, { ...s, people: addPerson(s.people, ev.pubkey, r, ev.created_at) })
      }
    }
  }

  // NIP-F4 episodes (signed by the show) and podstr episodes (signed by the podcaster): a row when the signer passes
  // the gate, a host the show names does, or someone who does listed the show.
  const episodes = [...index.others.values()].filter(e => e.kind !== KIND.note).concat([...index.podstr.values()])
  for (const ev of episodes) {
    const author = ev.pubkey.toLowerCase()
    if (blocked(author)) continue
    const ep = nostrEpisode(ev)
    if (!ep) continue
    const r = ring(author)
    const hostRing = claimsOf(author).hosts.map(ring).reduce(better, null)
    if (!r && !hostRing && !shows.has(author)) continue
    let s = show(author)
    const best = better(r, hostRing)
    if (best) s = { ...s, people: addPerson(s.people, author, best, ev.created_at) }
    shows.set(author, { ...s, episodes: [...s.episodes, ep] })
    if (r) for (const u of feedUrls(ev)) addFeed(u, "link", ev, r)
  }

  // NIP-F4 show metadata, for shows already in, or whose key or a host passes the gate.
  for (const [author, ev] of index.showMeta) {
    if (blocked(author)) continue
    const { hosts, claimed } = claimsOf(author)
    const best = [author, ...hosts].map(ring).reduce(better, null)
    if (!shows.has(author) && !best) continue
    let s = {
      ...show(author), title: value(ev, "title") ?? value(ev, "name"), summary: value(ev, "description") ?? (ev.content || null),
      imageUrl: httpUrl(value(ev, "image")), website: httpUrl(value(ev, "website")), hosts, claimedHosts: claimed.filter(pk => !blocked(pk)),
    }
    if (best) s = { ...s, people: addPerson(s.people, author, best, ev.created_at) }
    shows.set(author, s)
  }

  // Fountain-style notes: NIP-73 mentions and RSS links. Judged as notes, so the mute list applies.
  for (const ev of index.others.values()) {
    if (ev.kind !== KIND.note) continue
    const r = ringOf(judgeNote(ev, gate, { reach: "webAndHop3" }))
    if (!r) continue
    const ids = podcastIdsInTags(ev.tags)
    // A note with a made-up GUID is bot output as a whole.
    if (ids.some(x => isFakeGuid(x.id.guid))) continue
    for (const u of feedUrls(ev)) addFeed(u, "link", ev, r)
    const showRef = ids.find(x => x.id.type === "show")
    const eps = ids.filter(x => x.id.type === "episode")
    for (const { id, hint } of eps.length ? eps : showRef ? [showRef] : []) {
      const key = podcastValue(id)
      let m = mentions.get(key) ?? { podcastId: id, showId: null, hint: null, people: noPeople(), noteIds: [] }
      if (id.type !== "show" && !m.showId && showRef) m = { ...m, showId: showRef.id }
      if (!m.hint && hint) m = { ...m, hint }
      mentions.set(key, { ...m, people: addPerson(m.people, ev.pubkey, r, ev.created_at), noteIds: m.noteIds.includes(ev.id) ? m.noteIds : [...m.noteIds, ev.id] })
    }
  }

  return {
    feeds: ranked([...feeds.values()]),
    shows: ranked([...shows.values()]
      .map(s => ({ ...s, episodes: [...s.episodes].sort((a, b) => b.published - a.published) }))
      .filter(s => s.episodes.length || s.people.pubkeys.length)),
    mentions: ranked([...mentions.values()]),
  }
}

export const isEmptyResult = r => !r || (!r.feeds.length && !r.shows.length && !r.mentions.length)
