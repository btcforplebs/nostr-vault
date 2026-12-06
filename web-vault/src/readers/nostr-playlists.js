// Playlists your follows posted on Nostr: kind 34139 (gruuv, Sunami; RESEARCH NV_GRUUV_FIT_2026_12_05). A playlist
// is a title, art and an ordered list of `a` addresses of songs (36787, or a zapstr 31337). Read from each follow's
// own relays (nostr-music.js musicRelayPlan); its songs are taken from the follows' songs already loaded, and the
// rest asked by address. Soft-deleted playlists (a bare ["deleted"] tag) are dropped after the newest-version pick.
import { followOutboxes } from "../net/relay-suggestions.js"
import { pool, uniq } from "../net/pool.js"
import { SONG_KINDS, musicRelayPlan, parseSong, personSongs } from "./nostr-music.js"

export const PLAYLIST_KIND = 34139

const webUrl = raw => {
  const s = String(raw ?? "").trim()
  try { const u = new URL(s); return (u.protocol === "https:" || u.protocol === "http:") && u.hostname ? s : null } catch { return null }
}

/** A playlist, or null (no `d`, no title, no song in it).
 *  -> { id, pubkey, d, address, createdAt, title, description, art, refs: [song address], deleted } */
export function parsePlaylist(ev) {
  if (ev?.kind !== PLAYLIST_KIND) return null
  const tags = Array.isArray(ev.tags) ? ev.tags : []
  const first = name => tags.find(t => t?.[0] === name && String(t[1] ?? "").trim())?.[1]?.trim() ?? null
  const d = first("d"), title = first("title") ?? first("name")
  const refs = uniq(tags.filter(t => t?.[0] === "a" && t[1]).map(t => String(t[1]).trim())
    .filter(a => { const [k, pk, ...rest] = a.split(":"); return SONG_KINDS.includes(Number(k)) && /^[0-9a-f]{64}$/i.test(pk) && rest.join(":") })
    .map(a => { const [k, pk, ...rest] = a.split(":"); return `${k}:${pk.toLowerCase()}:${rest.join(":")}` }))
  if (!d || !title || !refs.length) return null
  const pubkey = String(ev.pubkey).toLowerCase()
  return {
    id: ev.id, pubkey, d, address: `${PLAYLIST_KIND}:${pubkey}:${d}`, createdAt: ev.created_at ?? 0, title,
    description: first("description") ?? first("summary") ?? (String(ev.content ?? "").trim() || null),
    art: webUrl(first("image") ?? first("cover") ?? first("thumb")), refs, deleted: tags.some(t => t?.[0] === "deleted"),
  }
}

/** The newest version of each playlist, minus soft-deleted ones, newest first. */
export function latestPlaylists(lists) {
  const by = new Map()
  for (const p of lists) {
    const had = by.get(p.address)
    if (!had || p.createdAt > had.createdAt || (p.createdAt === had.createdAt && p.id < had.id)) by.set(p.address, p)
  }
  return [...by.values()].filter(p => !p.deleted).sort((a, b) => b.createdAt - a.createdAt || (a.id < b.id ? -1 : 1))
}

/** Your follows' playlists. `query`/`fetchLists` are for tests. */
export async function followsPlaylists({ vault, follows, readRelays, query = (r, f, o) => pool.querySync(r, f, o), fetchLists = followOutboxes }) {
  const authors = uniq(follows)
  if (!authors.length) return []
  const lists = await Promise.resolve(fetchLists({ vault, follows: authors, relays: readRelays })).catch(() => new Map())
  const asks = []
  for (const [url, pks] of musicRelayPlan(authors, lists ?? new Map(), readRelays)) for (let i = 0; i < pks.length; i += 300) {
    asks.push(Promise.resolve(query([url], { kinds: [PLAYLIST_KIND], authors: pks.slice(i, i + 300), limit: 200 }, { maxWait: 8000 })).catch(() => []))
  }
  const mine = new Set(authors)
  return latestPlaylists((await Promise.all(asks)).flat().filter(e => mine.has(e?.pubkey)).map(parsePlaylist).filter(Boolean))
}

/** A playlist's songs in its own order: from `known` (songs already loaded), the rest asked by address on `relays`.
 *  A song that is gone or soft-deleted is skipped. */
export async function playlistSongs(list, known, relays, { query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const have = new Map(known.map(s => [s.address, s]))
  const missing = list.refs.filter(a => !have.has(a))
  if (missing.length && relays?.length) {
    const byAuthor = new Map()
    for (const a of missing) { const [k, pk, ...rest] = a.split(":"); const key = `${k}:${pk}`; byAuthor.set(key, [...(byAuthor.get(key) ?? []), rest.join(":")]) }
    const asks = [...byAuthor].map(([key, ds]) => {
      const [k, pk] = key.split(":")
      return Promise.resolve(query(uniq(relays), { kinds: [Number(k)], authors: [pk], "#d": ds, limit: ds.length * 2 }, { maxWait: 8000 })).catch(() => [])
    })
    const found = (await Promise.all(asks)).flat().filter(e => missing.includes(`${e?.kind}:${String(e?.pubkey).toLowerCase()}:${e?.tags?.find(t => t[0] === "d")?.[1]}`))
    // Newest version of each address wins, so one deleted on any relay stays gone.
    const by = new Map()
    for (const s of found.map(parseSong).filter(Boolean)) { const had = by.get(s.address); if (!had || s.createdAt > had.createdAt) by.set(s.address, s) }
    for (const [a, s] of by) have.set(a, s)
  }
  return list.refs.map(a => have.get(a)).filter(s => s && !s.deleted)
}

/** One person's music for their profile Music tab (Logen 2026-12-06, RESEARCH NV_PROFILE_MUSIC §4 B): their songs
 *  (nostr-music.js personSongs) and their 34139s, asked at once from their write relays and yours. Lives here, not in
 *  nostr-music.js, so the two readers don't import each other. -> { songs, lists } */
export async function personMusic(pubkey, relays, { query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const [songs, evs] = await Promise.all([
    personSongs(pubkey, relays, { query }),
    Promise.resolve(query(uniq(relays), { kinds: [PLAYLIST_KIND], authors: [pubkey], limit: 50 }, { maxWait: 8000 })).catch(() => []),
  ])
  return { songs, lists: latestPlaylists(evs.filter(e => e?.pubkey === pubkey).map(parsePlaylist).filter(Boolean)) }
}

/** The profile's shelf: each of `pubkey`'s lists with its tracks, in the list's order, taken from `songs` (theirs,
 *  already loaded and filtered). Refs to anyone else's songs, and songs not loaded or gone, are dropped; a list with
 *  none left is not shown. `label` is "Albums" when every list is only their own songs (Sunami calls these
 *  playlists, but each is an album), else "Playlists". -> { label, lists: [{ ...list, tracks: [song] }] } */
export function profileShelf(lists, songs, pubkey) {
  const have = new Map(songs.map(s => [s.address, s]))
  const own = a => a.split(":")[1] === pubkey
  const mine = (lists ?? []).filter(l => l.pubkey === pubkey)
    .map(l => ({ ...l, tracks: l.refs.filter(own).map(a => have.get(a)).filter(Boolean) }))
    .filter(l => l.tracks.length)
  return { label: mine.every(l => l.refs.every(own)) ? "Albums" : "Playlists", lists: mine }
}
