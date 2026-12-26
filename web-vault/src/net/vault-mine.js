// What the Vault search reads besides your own notes (net/vault-search.js, Logen 12-02: "only your own stuff"): the
// notes you reposted, liked and bookmarked, read once per search session and then matched in memory per query.
// This browser's stores answer first. The feed store drops other people's notes after 8 days (haven-go feedsync.go), so
// a liked note missing there is asked of the relays once, in the background (net/vault-search-session.js).

export const REPOST_KINDS = [6, 16]
export const LIKE_KIND = 7
/** Newest reposts / likes read: enough for years of use, and bounded so a heavy liker's search still opens fast. */
export const MINE_LIMIT = 5000
/** Read in pages of this many: a store asked for more than 1,000 at once answers with 250 (haven-go/idbstore). */
export const MINE_PAGE = 1000
/** Missing notes asked of the relays: at most this many a session, this many ids an ask, this many asks at once. */
export const CATCH_UP = { max: 2000, ids: 100, atOnce: 3 }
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

/** What `me` wrote of `kinds` in one store, newest first, a page at a time. */
async function pagesOf(store, me, kinds) {
  const seen = new Map()
  let until = null
  while (seen.size < MINE_LIMIT) {
    const evs = await store.query({ kinds, authors: [me], limit: MINE_PAGE, ...(until === null ? {} : { until }) }).catch(() => [])
    const before = seen.size
    for (const ev of evs) if (ev?.pubkey === me && kinds.includes(ev.kind)) seen.set(ev.id, ev)
    if (evs.length < MINE_PAGE) break
    const oldest = Math.min(...evs.map(ev => ev.created_at))
    // `until` includes its own second, so a page of nothing new sits on one second: step past it.
    until = seen.size === before ? oldest - 1 : oldest
  }
  return [...seen.values()]
}

/** The newest of `kinds` you wrote, across the stores, each once, newest first. */
async function ownOf(stores, me, kinds) {
  const seen = new Map()
  for (const ev of (await Promise.all(stores.map(s => pagesOf(s, me, kinds)))).flat()) seen.set(ev.id, ev)
  return [...seen.values()].sort((a, b) => b.created_at - a.created_at).slice(0, MINE_LIMIT)
}

/** Your reposts and likes, and the notes the stores hold for them. -> { reposts, likes: the reactions, notes: Map(id -> event) } */
export async function readMine(stores, me) {
  const [reposts, reactions] = await Promise.all([ownOf(stores, me, REPOST_KINDS), ownOf(stores, me, [LIKE_KIND])])
  const likes = reactions.filter(r => r.content !== "-") // a downvote isn't a like
  const notes = await byIds(stores, [...reposts.filter(r => !embedded(r)), ...likes].map(targetOf))
  return { reposts, likes, notes }
}

/** readMine as the notes themselves, newest action first, each once. */
export function resolveMine({ reposts, likes, notes }) {
  const resolve = list => {
    const seen = new Set(), out = []
    for (const r of list) {
      const ev = (REPOST_KINDS.includes(r.kind) && embedded(r)) || notes.get(targetOf(r))
      if (ev && !seen.has(ev.id)) { seen.add(ev.id); out.push(ev) }
    }
    return out
  }
  return { reposts: resolve(reposts), likes: resolve(likes) }
}

/** The notes you liked or reposted that no store holds, the newest action first. -> [id] */
export function missingOf({ reposts, likes, notes }) {
  const want = [...reposts.filter(r => !embedded(r)), ...likes].sort((a, b) => b.created_at - a.created_at).map(targetOf)
  return [...new Set(want)].filter(id => id && !notes.has(id))
}

// Ids already asked for by this page: opening the search again doesn't ask for a note nobody has a second time.
const askedFor = new Set()
export const forgetAsked = () => askedFor.clear()
/** Asks `ask(ids)` -> Promise<[event]> for `ids` a few at a time; `onFound([event])` as each answer lands. `live()`
 *  false stops it. -> how many were found */
export async function catchUp(ids, { ask, onFound, live = () => true, max = CATCH_UP.max }) {
  const want = ids.filter(id => !askedFor.has(id)).slice(0, max), chunks = []
  for (let i = 0; i < want.length; i += CATCH_UP.ids) chunks.push(want.slice(i, i + CATCH_UP.ids))
  let found = 0
  const worker = async () => {
    while (chunks.length && live()) {
      const part = chunks.shift()
      const evs = await ask(part).catch(() => null)
      if (!evs) continue // not answered: asked again next time
      for (const id of part) askedFor.add(id)
      const got = [...new Map(evs.filter(ev => part.includes(ev?.id)).map(ev => [ev.id, ev])).values()]
      found += got.length
      if (got.length && live()) onFound(got)
    }
  }
  await Promise.all(Array.from({ length: CATCH_UP.atOnce }, worker))
  return found
}
