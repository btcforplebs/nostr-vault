// What the Vault search reads besides your own notes (net/vault-search.js, Logen 12-02: "only your own stuff"): the
// notes you reposted, liked and bookmarked, read once per search session and then matched in memory per query.
// Reposts and likes come from this browser's stores only; bookmarks also ask the relays, as Vault › Bookmarks does.

export const REPOST_KINDS = [6, 16]
export const LIKE_KIND = 7
/** Newest reposts / likes read: enough for years of use, and bounded so a heavy liker's search still opens fast. */
export const MINE_LIMIT = 2000
const HEX64 = /^[0-9a-f]{64}$/
const ID_CHUNK = 500

/** The note a repost or reaction points at: the last `e` tag (NIP-18 / NIP-25). */
export function targetOf(ev) {
  const e = (ev?.tags ?? []).filter(t => t[0] === "e" && HEX64.test(t[1] ?? "")).at(-1)
  return e ? e[1] : null
}

/** A repost's own copy of the note (NIP-18 content), when it is a real, matching event. */
export function embedded(ev) {
  try {
    const inner = JSON.parse(ev.content)
    const want = targetOf(ev)
    return inner && typeof inner === "object" && HEX64.test(inner.id ?? "") && typeof inner.content === "string" && (!want || inner.id === want) ? inner : null
  } catch { return null }
}

/** Events by id from the local stores, in chunks. -> Map(id -> event) */
export async function byIds(stores, ids) {
  const want = [...new Set(ids.filter(id => HEX64.test(id ?? "")))]
  const out = new Map()
  for (let i = 0; i < want.length; i += ID_CHUNK) {
    const part = want.slice(i, i + ID_CHUNK)
    const found = await Promise.all(stores.map(s => s.query({ ids: part, limit: part.length }).catch(() => [])))
    for (const ev of found.flat()) if (ev?.id && !out.has(ev.id)) out.set(ev.id, ev)
  }
  return out
}

/** The newest of `kinds` you wrote, across the stores, each once, newest first. */
async function ownOf(stores, me, kinds) {
  const evs = (await Promise.all(stores.map(s => s.query({ kinds, authors: [me], limit: MINE_LIMIT }).catch(() => [])))).flat()
  const seen = new Map()
  for (const ev of evs) if (ev?.pubkey === me && kinds.includes(ev.kind) && !seen.has(ev.id)) seen.set(ev.id, ev)
  return [...seen.values()].sort((a, b) => b.created_at - a.created_at).slice(0, MINE_LIMIT)
}

/**
 * Your reposts, likes and bookmarks as the notes they point at. `bookmarked()` -> Promise<[event|null]> (the bookmark
 * list's notes, bookmark-notes.js fetchEntries). -> { reposts, likes, bookmarks }: events, newest action first, each once.
 */
export async function loadMine(stores, me, { bookmarked = async () => [] } = {}) {
  const [reposts, likes, marks] = await Promise.all([ownOf(stores, me, REPOST_KINDS), ownOf(stores, me, [LIKE_KIND]), bookmarked().catch(() => [])])
  const liked = likes.filter(r => r.content !== "-") // a downvote isn't a like
  const need = [...reposts.filter(r => !embedded(r)), ...liked].map(targetOf)
  const found = await byIds(stores, need)
  const resolve = list => {
    const seen = new Set(), out = []
    for (const r of list) {
      const ev = (REPOST_KINDS.includes(r.kind) && embedded(r)) || found.get(targetOf(r))
      if (ev && !seen.has(ev.id)) { seen.add(ev.id); out.push(ev) }
    }
    return out
  }
  const bookmarks = [], seen = new Set()
  for (const ev of marks) if (ev?.id && !seen.has(ev.id)) { seen.add(ev.id); bookmarks.push(ev) }
  return { reposts: resolve(reposts), likes: resolve(liked), bookmarks }
}
