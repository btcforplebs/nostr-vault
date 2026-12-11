// The Router and the Planner (relay loading plan §1, lane W-L; the engine's E3 twin). The Router answers "which relays
// for this intent" from the relay directory (relay-directory.js); the Planner turns many asks into few REQs, one per
// relay per 50 ms, authors cut 100 per filter. Pure functions: the screens' modules call them and hand the result to
// pool.js. Rules: docs/relay-loading/vectors.json "router" and "planner", README.md.
import { relayKey, INDEX_ONLY, INDEXERS } from "./relay-directory.js"
import { isDead } from "./pool.js"

export const POSTS_COVERAGE = 2
export const POSTS_MAX_EXTRA = 20
export const REPLIES_AUTHOR_READ = 3
export const NOTE_AUTHOR_WRITE = 3
export const PUBLISH_READ_PER_TAGGED = 2
export const PLANNER_MERGE_WINDOW_MS = 50
export const PLANNER_AUTHORS_PER_FILTER = 100

/** Keys of `urls` this page may read notes from: normalised, not index-only, not dead (`dead(key)`), not in `skip`,
 *  once each, in order. */
export function usable(urls, { dead = isDead, skip = new Set(), notes = true } = {}) {
  const out = []
  for (const raw of urls ?? []) {
    const k = relayKey(raw)
    if (!k || (notes && INDEX_ONLY.has(k)) || dead(k) || skip.has(k) || out.includes(k)) continue
    out.push(k)
  }
  return out
}

/** Append to `set` the first `n` of `urls` not in it yet, the ones already in it counting toward `n`. */
function takeInto(set, urls, n) {
  let have = urls.filter(u => set.includes(u)).length
  for (const u of urls) { if (have >= n) break; if (!set.includes(u)) { set.push(u); have++ } }
  return set
}

/**
 * Someone's posts (Following, a profile, By person): each author asked on `coverage` of their write relays, one of
 * `ownRead` on their list counting as one, the rest covered greedily by at most `maxExtra` extra relays. Greedy pick:
 * the relay reaching the most authors still short; an author no relay reaches yet counts double (the web's rule since
 * #3467: a first relay for someone beats a second for someone else); ties by the smaller key.
 * `lists`: Map pubkey -> write relays, or null / absent for no 10002. `unavailable`: keys that just failed, refused
 * or are in backoff, treated as dead for this plan. `publicFallback`: { enabled, relays } (the user's "Also look on
 * public relays"); only then are the no-list authors asked on those relays, past the cap.
 * -> { extra: Map key -> [pubkey], ownOnly: [pubkey], noList: [pubkey], unreached: [pubkey], fallback: Map key -> [pubkey] }
 */
export function postsPlan(authors, lists, ownRead = [], { coverage = POSTS_COVERAGE, maxExtra = POSTS_MAX_EXTRA, unavailable = [], dead = isDead, publicFallback = null } = {}) {
  const avoid = new Set([...unavailable].map(relayKey).filter(Boolean))
  const own = new Set(usable(ownRead, { dead }))
  const candidates = new Map(), short = new Map(), reached = new Map()
  const ownOnly = [], noList = [], unreached = []
  for (const pk of new Set(authors)) {
    const write = lists?.get?.(pk)
    if (!write) { noList.push(pk); continue }
    const all = usable(write, { dead })
    const keys = all.filter(k => !avoid.has(k))
    if (all.length && !keys.length) { unreached.push(pk); continue }
    const mine = keys.filter(k => own.has(k)).length
    const need = Math.min(coverage, keys.length) - mine
    if (need <= 0) { ownOnly.push(pk); continue }
    short.set(pk, need)
    reached.set(pk, mine)
    for (const k of keys) {
      if (own.has(k)) continue
      if (!candidates.has(k)) candidates.set(k, new Set())
      candidates.get(k).add(pk)
    }
  }
  const extra = new Map()
  while (extra.size < maxExtra) {
    let best = null, bestGain = 0
    for (const [k, who] of candidates) {
      let gain = 0
      for (const a of who) if (short.get(a) > 0) gain += reached.get(a) ? 1 : 2
      if (gain && (gain > bestGain || (gain === bestGain && k < best))) { best = k; bestGain = gain }
    }
    if (!best) break
    const picked = [...candidates.get(best)].filter(a => short.get(a) > 0).sort()
    for (const a of picked) { short.set(a, short.get(a) - 1); reached.set(a, reached.get(a) + 1) }
    candidates.delete(best)
    extra.set(best, picked)
  }
  const fallback = new Map()
  if (publicFallback?.enabled && noList.length) {
    for (const k of usable(publicFallback.relays, { dead, skip: new Set([...own, ...avoid]) })) fallback.set(k, [...noList].sort())
  }
  return { extra, ownOnly: ownOnly.sort(), noList: noList.sort(), unreached: unreached.sort(), fallback }
}

/** Replies and reactions to a note: your read relays, then its e-tag hint, then the first REPLIES_AUTHOR_READ read
 *  relays of its author (NIP-65: replies to them land there). `authorRead`: their read relays or null. -> [key] */
export function repliesRelays(ownRead, hint, authorRead, { dead = isDead } = {}) {
  const out = usable(ownRead, { dead })
  takeInto(out, usable(hint ? [hint] : [], { dead }), 1)
  for (const k of usable(authorRead, { dead }).filter(k => !out.includes(k)).slice(0, REPLIES_AUTHOR_READ)) out.push(k)
  return out
}

/** A note that isn't held: asked tier by tier — its hint, then NOTE_AUTHOR_WRITE of its author's write relays, then
 *  the indexers. Empty tiers are left out. -> [[key]] */
export function noteTiers(hint, authorWrite, { dead = isDead } = {}) {
  const seen = new Set(), tiers = []
  const tier = keys => { const t = keys.filter(k => !seen.has(k)); t.forEach(k => seen.add(k)); if (t.length) tiers.push(t) }
  tier(usable(hint ? [hint] : [], { dead }))
  tier(usable(authorWrite, { dead }).filter(k => !seen.has(k)).slice(0, NOTE_AUTHOR_WRITE))
  tier(INDEXERS.slice())
  return tiers
}

/** Your mentions: your read relays. -> [key] */
export const mentionsRelays = (ownRead, { dead = isDead } = {}) => usable(ownRead, { dead })

/** Where a DM to `recipient` goes: their 10050 only, never anywhere else (lean §0 decision 6, NIP-17).
 *  -> { relays: [key], error: null | "no_dm_relays" } */
export function dmSendRelays(recipientDm, { dead = isDead } = {}) {
  const relays = usable(recipientDm, { dead, notes: false })
  return { relays, error: relays.length ? null : "no_dm_relays" }
}

/** Where your own DMs are read: your 10050, with NIP-42. -> { relays: [key], auth: true } */
export const dmReadRelays = (ownDm, { dead = isDead } = {}) => ({ relays: usable(ownDm, { dead, notes: false }), auth: true })

/** Where a post goes: your write relays, plus PUBLISH_READ_PER_TAGGED read relays of each tagged person (one already
 *  in the set counting as one of theirs). `readOf(pk)`: their read relays or null. -> [key] */
export function publishRelays(ownWrite, tagged, readOf, { dead = isDead } = {}) {
  const out = usable(ownWrite, { dead })
  for (const pk of tagged ?? []) takeInto(out, usable(readOf(pk), { dead }), PUBLISH_READ_PER_TAGGED)
  return out
}

/** A filter's shape without its authors: asks with the same shape to the same relay are merged. */
const shapeOf = filter => { const { authors, ...rest } = filter; return JSON.stringify(Object.keys(rest).sort().map(k => [k, rest[k]])) }

/**
 * Merge asks into REQs (vectors "planner.merge"): a window opens on the first ask and closes PLANNER_MERGE_WINDOW_MS
 * later; inside it, asks to the same relay whose filters match on every field but `authors` merge, their authors
 * sorted and cut PLANNER_AUTHORS_PER_FILTER a filter. One REQ per relay per window, filters in first-seen order.
 * `asks`: [{ t_ms, relay, filter }] in time order. -> [{ at_ms, relay, filters }]
 */
export function mergeAsks(asks, { windowMs = PLANNER_MERGE_WINDOW_MS, perFilter = PLANNER_AUTHORS_PER_FILTER } = {}) {
  const out = []
  let window = null
  const flush = () => {
    if (!window) return
    for (const [relay, shapes] of window.relays) {
      const filters = []
      for (const { filter, authors } of shapes.values()) {
        if (!authors) { filters.push(filter); continue }
        const sorted = [...authors].sort()
        for (let i = 0; i < sorted.length; i += perFilter) filters.push({ ...filter, authors: sorted.slice(i, i + perFilter) })
      }
      out.push({ at_ms: window.at + windowMs, relay, filters })
    }
    window = null
  }
  for (const { t_ms, relay, filter } of asks) {
    if (window && t_ms >= window.at + windowMs) flush()
    if (!window) window = { at: t_ms, relays: new Map() }
    const key = relayKey(relay) ?? relay
    if (!window.relays.has(key)) window.relays.set(key, new Map())
    const shapes = window.relays.get(key), shape = shapeOf(filter)
    if (!shapes.has(shape)) { const { authors, ...rest } = filter; shapes.set(shape, { filter: rest, authors: authors ? new Set() : null }) }
    const s = shapes.get(shape)
    if (filter.authors) for (const a of filter.authors) s.authors.add(a)
  }
  flush()
  return out
}

/** A live merger for the page: `ask(relay, filter)` within the same window share one REQ per relay (`send(relay,
 *  filters)`, which the caller wires to the pool). -> { ask(relay, filter): void } */
export function planner(send, { windowMs = PLANNER_MERGE_WINDOW_MS, timer = (fn, ms) => setTimeout(fn, ms), now = () => Date.now() } = {}) {
  let pending = null
  return {
    ask(relay, filter) {
      if (!pending) { pending = []; const start = now(); timer(() => { const asks = pending; pending = null; for (const r of mergeAsks(asks, { windowMs })) send(r.relay, r.filters) }, windowMs); pending.start = start }
      pending.push({ t_ms: pending.start, relay, filter })
    },
  }
}
