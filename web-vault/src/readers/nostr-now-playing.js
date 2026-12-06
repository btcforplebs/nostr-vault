// "Listening now": what your follows are playing, from their NIP-38 music status (kind 30315, d "music"; gruuv,
// Amethyst, and our own Share Portal write it; RESEARCH NV_GRUUV_FIT_2026_12_05). One per person, newest. A status
// past its `expiration`, or older than two hours with none, is over. Read from each follow's own relays
// (nostr-music.js musicRelayPlan). Blocks and mutes apply when drawing.
import { followOutboxes } from "../net/relay-suggestions.js"
import { isMutedNote } from "../net/blocks.js"
import { pool, uniq } from "../net/pool.js"
import { musicRelayPlan } from "./nostr-music.js"

export const STATUS_KIND = 30315
export const LOOK_BACK_S = 6 * 3600
export const NO_EXPIRY_S = 2 * 3600

const webUrl = raw => {
  const s = String(raw ?? "").trim()
  try { const u = new URL(s); return (u.protocol === "https:" || u.protocol === "http:") && u.hostname ? s : null } catch { return null }
}

/** A music status still playing at `now` (unix seconds), or null. -> { id, pubkey, createdAt, text, link, expires } */
export function parseNowPlaying(ev, now) {
  if (ev?.kind !== STATUS_KIND) return null
  const tags = Array.isArray(ev.tags) ? ev.tags : []
  const first = name => tags.find(t => t?.[0] === name && String(t[1] ?? "").trim())?.[1]?.trim() ?? null
  if (first("d") !== "music") return null
  const text = String(ev.content ?? "").trim()
  if (!text) return null
  const createdAt = ev.created_at ?? 0
  const exp = Number(first("expiration"))
  const expires = Number.isFinite(exp) && exp > 0 ? exp : null
  if (expires ? expires <= now : createdAt + NO_EXPIRY_S < now) return null
  return { id: ev.id, pubkey: String(ev.pubkey).toLowerCase(), createdAt, text, link: webUrl(first("r")), expires }
}

/** The newest status per person (a newer cleared or ended one hides an older one), still playing, newest first. */
export function latestNowPlaying(events, now) {
  const by = new Map()
  for (const e of events) {
    if (e?.kind !== STATUS_KIND || !e.tags?.some(t => t[0] === "d" && t[1] === "music")) continue
    const pk = String(e.pubkey).toLowerCase(), had = by.get(pk)
    if (!had || e.created_at > had.created_at || (e.created_at === had.created_at && e.id < had.id)) by.set(pk, e)
  }
  return [...by.values()].map(e => parseNowPlaying(e, now)).filter(Boolean).sort((a, b) => b.createdAt - a.createdAt)
}

/** Minus someone blocked, or a status the mute list hides (a muted word, the event as a muted thread). */
export const visibleNowPlaying = (list, blocked) => (blocked
  ? list.filter(p => !blocked.has(p.pubkey) && !isMutedNote({ id: p.id, pubkey: p.pubkey, kind: 1, content: p.text, tags: [] }, blocked))
  : list)

/** Your follows' music statuses. `query`/`fetchLists`/`now` are for tests. */
export async function followsNowPlaying({ vault, follows, readRelays, now = Math.floor(Date.now() / 1000),
  query = (r, f, o) => pool.querySync(r, f, o), fetchLists = followOutboxes }) {
  const authors = uniq(follows)
  if (!authors.length) return []
  const lists = await Promise.resolve(fetchLists({ vault, follows: authors, relays: readRelays })).catch(() => new Map())
  const asks = []
  for (const [url, pks] of musicRelayPlan(authors, lists ?? new Map(), readRelays)) for (let i = 0; i < pks.length; i += 300) {
    asks.push(Promise.resolve(query([url], { kinds: [STATUS_KIND], authors: pks.slice(i, i + 300), "#d": ["music"], since: now - LOOK_BACK_S, limit: 500 },
      { maxWait: 8000 })).catch(() => []))
  }
  const mine = new Set(authors)
  return latestNowPlaying((await Promise.all(asks)).flat().filter(e => mine.has(e?.pubkey)), now)
}
