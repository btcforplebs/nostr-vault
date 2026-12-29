// Songs posted on Nostr (Audio plan B3; iPhone NostrTrack + NostrMusicSource, Android NostrTrack.kt +
// NostrMusicViewModel): kind 36787 (the music-track kind Wavlake, gruuv, sunami, nostria and Amethyst write) and
// zapstr-style 31337 with an audio link. Kind 1808 is left out: it is mostly voice notes now, not songs.
// Your follows' songs are read from each author's own relays (Logen 2026-12-01): a listed author only on relays in
// their NIP-65 list, one with no list on your read relays. Every author is also asked on our own relays (the
// recommended pair and the account's write relays, where this app publishes): an author whose list is stale (Logen's
// BTCforPlebs song, 2026-12-07: its 10002 named only localhost + nos.lol, the song sat on primal + btcforplebs) was
// never asked where the song lives. Your own songs are in it too (RESEARCH/NV_MUSIC_TAB_CHECK_2026_12_07.md). No per-author cap; blocks and mutes apply; the pool checks
// every signature (pool.js verifyRelayEvent).
import { outboxKey, outboxPlan } from "../net/feed-outbox-plan.js"
import { followOutboxes } from "../net/relay-suggestions.js"
import { meshHost } from "../net/mesh-host.js"
import { isMutedNote } from "../net/blocks.js"
import { pool, RECOMMENDED_RELAYS, uniq } from "../net/pool.js"
import { parseZapSplits } from "./zap-splits.js"

export const SONG_KINDS = [36787, 31337]
const AUDIO_EXT = new Set(["mp3", "m4a", "aac", "ogg", "oga", "opus", "flac", "wav", "mp4"])

const webUrl = raw => {
  const s = String(raw ?? "").trim()
  try { const u = new URL(s); return (u.protocol === "https:" || u.protocol === "http:") && u.hostname ? s : null } catch { return null }
}
const pageLink = raw => { const u = webUrl(raw); return u && !meshHost(u) ? u : null } // never a .fips page (net/mesh-host.js)
const hostOf = s => { try { return new URL(s).hostname.toLowerCase() } catch { return "" } }
const isAudioPath = s => { try { return AUDIO_EXT.has(new URL(s).pathname.split(".").pop().toLowerCase()) } catch { return false } }
const imeta = tag => Object.fromEntries(tag.slice(1).map(p => [p.slice(0, p.indexOf(" ")), p.slice(p.indexOf(" ") + 1)]).filter(([k]) => k).reverse())

/** Seconds from a `duration` tag: "178", "84.5", or milliseconds ("179775", seen on 31337). */
export function seconds(raw) {
  const v = Number(String(raw ?? "").trim())
  if (!Number.isFinite(v) || v <= 0) return null
  const s = v > 36_000 ? v / 1000 : v
  return s >= 1 ? Math.round(s) : null
}

/** A track or disc number from "3" or "3/12" (gruuv's track_number, disc_number), else null. */
export function position(raw) {
  const v = Number.parseInt(String(raw ?? "").trim().split("/")[0], 10)
  return Number.isFinite(v) && v > 0 ? v : null
}

/** A song, or null for anything that isn't a playable one (no `d`, no title, no http(s) audio link, a reused 31337).
 *  -> { id: event id, kind, pubkey, d, address, createdAt, title, artist, album, audioUrl, fallbacks, art, duration,
 *       wavlakeId, isPreview, pageUrl, hashtags, trackNumber, discNumber, deleted, splits }
 *  `splits`: who a zap pays instead of the author (NIP-57 zap tags, zap-splits.js), [] for the author alone.
 *  A soft-deleted song (gruuv re-publishes it with a bare ["deleted"] tag) parses with deleted: true, so the newest
 *  version of its address wins over an older live copy on another relay and is then dropped (latestSongs). */
export function parseSong(ev) {
  if (!SONG_KINDS.includes(ev?.kind)) return null
  const tags = Array.isArray(ev.tags) ? ev.tags : []
  const first = name => tags.find(t => t?.[0] === name && String(t[1] ?? "").trim())?.[1]?.trim() ?? null
  const d = first("d")
  if (!d) return null
  const links = []
  const add = raw => { const u = webUrl(raw); if (u && !links.includes(u)) links.push(u) }
  add(first("url")); add(first("media"))
  for (const t of tags) if (t?.[0] === "imeta") {
    const f = imeta(t)
    if (f.url && (f.m ? f.m.startsWith("audio/") : isAudioPath(f.url))) add(f.url)
  }
  for (const t of tags) if (t?.[0] === "fallback") add(t[1])
  const audio = links.find(u => isAudioPath(u) || hostOf(u).endsWith("wavlake.com")) ?? (ev.kind === 36787 ? links[0] : null)
  const title = first("title") ?? first("subject")
  if (!audio || !title) return null
  const wavlake = first("client") === "wavlake" || hostOf(audio).endsWith("wavlake.com")
  const preview = first("access_mode") === "paywall" || audio.includes("preview=true")
  const deleted = tags.some(t => t?.[0] === "deleted")
  const alt = first("alt"), at = alt?.indexOf("https://") ?? -1
  const pubkey = String(ev.pubkey).toLowerCase()
  return {
    id: ev.id, kind: ev.kind, pubkey, d, address: `${ev.kind}:${pubkey}:${d}`, createdAt: ev.created_at ?? 0,
    title, artist: first("artist"), album: first("album"), audioUrl: audio, fallbacks: links.filter(u => u !== audio),
    art: webUrl(first("image") ?? first("cover") ?? first("thumb")), duration: seconds(first("duration")),
    wavlakeId: wavlake ? d.toLowerCase() : null, isPreview: preview,
    pageUrl: preview && at >= 0 ? pageLink(alt.slice(at).split(/\s+/)[0]) : null,
    hashtags: tags.filter(t => t?.[0] === "t" && t[1]).map(t => String(t[1]).trim().toLowerCase().replace(/^#/, "")),
    trackNumber: position(first("track_number")), discNumber: position(first("disc_number")), deleted,
    splits: parseZapSplits(tags),
  }
}

/** The newest version of each address, minus soft-deleted ones, newest first. One author's album stays together, in
 *  disc then track_number order, where its newest song falls (songs without a track number keep newest first). */
export function latestSongs(songs) {
  const by = new Map()
  for (const s of songs) {
    const had = by.get(s.address)
    if (!had || s.createdAt > had.createdAt || (s.createdAt === had.createdAt && s.id < had.id)) by.set(s.address, s)
  }
  const newest = [...by.values()].filter(s => !s.deleted).sort((a, b) => b.createdAt - a.createdAt || (a.id < b.id ? -1 : 1))
  const albumKey = s => (s.album && s.trackNumber ? `${s.pubkey}|${s.album.trim().toLowerCase()}` : null)
  const albums = new Map()
  for (const s of newest) { const k = albumKey(s); if (k) albums.set(k, [...(albums.get(k) ?? []), s]) }
  const out = []
  for (const s of newest) {
    const k = albumKey(s)
    if (!k) { out.push(s); continue }
    const group = albums.get(k)
    if (!group) continue
    albums.delete(k)
    out.push(...group.map((g, i) => [g, i]).sort(([a, i], [b, j]) =>
      (a.discNumber ?? 1) - (b.discNumber ?? 1) || a.trackNumber - b.trackNumber || i - j).map(([g]) => g))
  }
  return out
}

/** Drops the songs Wavlake's own catalog already shows (by track id). */
export const withoutWavlake = (songs, ids) => (ids?.size ? songs.filter(s => !s.wavlakeId || !ids.has(s.wavlakeId)) : songs)

/** Out: songs by someone blocked, and songs the mute list hides (a muted word in title/artist/album, a muted
 *  hashtag, the event as a muted thread). `blocked` is the web's block Set carrying mutes (blocks.js muteSet). */
export function visibleSongs(songs, blocked) {
  if (!blocked) return songs
  return songs.filter(s => !blocked.has(s.pubkey) && !isMutedNote({
    id: s.id, pubkey: s.pubkey, kind: 1, content: [s.title, s.artist, s.album].filter(Boolean).join(" "),
    tags: s.hashtags.map(h => ["t", h]),
  }, blocked))
}

/** Which relays to ask for whose songs: a listed author on relays in their list (your read relays it names, else
 *  outboxPlan's picks), an author with no usable list on your read relays, and every author on `ownRelays` (ours:
 *  where this app writes, so a stale list can't hide a song). `lists`: Map pubkey -> write relays.
 *  -> Map url -> [pubkey] (sorted) */
export function musicRelayPlan(authors, lists, readRelays, ownRelays = []) {
  const reads = uniq(readRelays).filter(r => outboxKey(r))
  const out = new Map()
  const put = (url, pk) => { if (!out.has(url)) out.set(url, new Set()); out.get(url).add(pk) }
  for (const pk of new Set(authors)) {
    const listed = new Set((lists.get(pk) ?? []).map(outboxKey).filter(Boolean))
    if (!listed.size) { reads.forEach(r => put(r, pk)); continue }
    for (const r of reads) if (listed.has(outboxKey(r))) put(r, pk)
  }
  for (const [url, pks] of outboxPlan(authors, lists, reads)) pks.forEach(pk => put(url, pk))
  // One URL per relay: an own relay the plan already has (maybe spelled with a trailing slash) is not asked twice.
  const have = new Map([...out.keys()].map(u => [outboxKey(u), u]))
  for (const r of uniq(ownRelays)) {
    const k = outboxKey(r)
    if (!k) continue
    const url = have.get(k) ?? r
    have.set(k, url)
    for (const pk of new Set(authors)) put(url, pk)
  }
  return new Map([...out].map(([u, s]) => [u, [...s].sort()]))
}

export const SONG_PAGE = 500
const MAX_PAGES = 8
const CHUNK = 300
/** Follows whose own relays have no songs are also asked here (gruuv's home relay; most of their uploads live on it). */
export const MUSIC_FALLBACK_RELAY = "wss://drops.basspistol.org"

/** Every song event `filter` matches on `url`, paged back with `until` while a page comes back full and brings new
 *  events (a bulk uploader no longer fills the 500 slots everyone on that relay shares). At most MAX_PAGES. */
export async function pagedSongs(url, filter, query) {
  const seen = new Map()
  let until
  for (let page = 0; page < MAX_PAGES; page++) {
    const evs = await Promise.resolve(query([url], { ...filter, limit: SONG_PAGE, ...(until ? { until } : {}) }, { maxWait: 8000 })).catch(() => [])
    let fresh = 0, oldest = Infinity
    for (const e of evs ?? []) {
      if (!e?.id) continue
      if (!seen.has(e.id)) { seen.set(e.id, e); fresh++ }
      if (Number.isFinite(e.created_at)) oldest = Math.min(oldest, e.created_at)
    }
    if ((evs?.length ?? 0) < SONG_PAGE || !fresh || !Number.isFinite(oldest)) break
    until = oldest
  }
  return [...seen.values()]
}

/** Our own relays for the Music tab: the recommended pair (primal, btcforplebs) and the account's write relays. */
export const ownMusicRelays = writeRelays => uniq([...RECOMMENDED_RELAYS, ...(writeRelays ?? [])]).filter(r => outboxKey(r))

/** Your follows' songs, and your own (`me`). `ownRelays`: ownMusicRelays. `query`/`fetchLists` are for tests.
 *  -> songs, newest first (unfiltered: blocks and mutes are applied when drawing, so a new block doesn't refetch) */
export async function followsSongs({ vault, follows, me = null, readRelays, ownRelays = [], query = (r, f, o) => pool.querySync(r, f, o), fetchLists = followOutboxes }) {
  const authors = uniq([...(follows ?? []), ...(me ? [String(me).toLowerCase()] : [])])
  if (!authors.length) return []
  const lists = await Promise.resolve(fetchLists({ vault, follows: authors, relays: readRelays })).catch(() => new Map())
  const plan = musicRelayPlan(authors, lists ?? new Map(), readRelays, ownRelays)
  const ask = async (url, pks) => {
    const asks = []
    for (let i = 0; i < pks.length; i += CHUNK) asks.push(pagedSongs(url, { kinds: SONG_KINDS, authors: pks.slice(i, i + CHUNK) }, query))
    return (await Promise.all(asks)).flat()
  }
  const mine = new Set(authors)
  const evs = (await Promise.all([...plan].map(([url, pks]) => ask(url, pks)))).flat().filter(e => mine.has(e?.pubkey))
  // Follows with nothing on their own relays: ask gruuv's relay for those authors only (never the whole catalogue).
  const found = new Set(evs.map(e => e.pubkey))
  const missing = authors.filter(pk => !found.has(pk))
  if (missing.length && !plan.has(MUSIC_FALLBACK_RELAY)) evs.push(...(await ask(MUSIC_FALLBACK_RELAY, missing)).filter(e => mine.has(e?.pubkey)))
  return latestSongs(evs.map(parseSong).filter(Boolean))
}

/** One person's songs (the profile Music tab): their write relays and yours. */
export async function personSongs(pubkey, relays, { query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const evs = await Promise.resolve(query(uniq(relays), { kinds: SONG_KINDS, authors: [pubkey], limit: 200 }, { maxWait: 8000 })).catch(() => [])
  return latestSongs(evs.filter(e => e?.pubkey === pubkey).map(parseSong).filter(Boolean))
}

/** A song as a player item (player.js, MusicScreen Tracks). */
export const songItem = (s, name = "") => ({
  id: `nostr:${s.address}`, title: s.title, artist: s.artist ?? name ?? "Nostr", art: s.art, mediaUrl: s.audioUrl,
  duration: s.duration, albumTitle: s.album, pageUrl: s.pageUrl, author: s.pubkey, splits: s.splits ?? [], isPreview: !!s.isPreview,
  source: { kind: "nostrTrack", id: s.address },
})
