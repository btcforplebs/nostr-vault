// The Following feed reads each follow where they post (NIP-65 outbox model, web row W-O1): the follows' own write
// relays, not only yours. The shared rule (Following missing-notes fix, Logen 6b349b81 / a2e2e9de; iPhone/Mac
// FeedOutboxPlan.swift, Android FeedOutboxPlan.kt, the engine's feedOutboxPlan): each follow is read from OUTBOX_PER_FOLLOW
// of their own write relays. One of yours on their list counts as one; the rest are covered greedily by at most
// OUTBOX_EXTRA_RELAYS extra relays, each asked only for the follows it was picked for. Reading one relay per follow lost
// ~20 % of their notes (RESEARCH/NV_FOLLOWING_GAPS_WEB_2026_12_10.md). A relay that just failed or refused
// (relay-health.js) is left out and its follows go to their next relay. A follow with no relay list is read from your
// relays alone, unless the user turned on "Also look on public relays" (public-fallback.js): then from DEFAULT_RELAYS too.
// The follows' write relays come from their kind 10002 (relay-suggestions.js followOutboxes) and are kept in this
// browser for OUTBOX_LISTS_KEEP_MS: Haven's /feed takes feed notes only, so the lists can't be kept there.
import { isDead, isRevivedOutbox, pool, DEFAULT_RELAYS, uniq } from "./pool.js"
import { followOutboxes } from "./relay-suggestions.js"
import { avoidedRelays } from "./relay-health.js"
import { publicFallbackOn } from "./public-fallback.js"

export const OUTBOX_EXTRA_RELAYS = 20
/** How many of each follow's own write relays the feed reads them from (Gossip/Amethyst do the same). */
export const OUTBOX_PER_FOLLOW = 2
export const OUTBOX_LISTS_KEEP_MS = 24 * 3600_000
// Write relays kept per follow: more than this is a list nobody else reads past either (plan §3: 2-4 is the norm).
const KEEP_PER_FOLLOW = 4
const IP_LITERAL = /^(\[.*\]|(0x[0-9a-f]+|\d+)(\.(0x[0-9a-f]+|\d+))*)$/i

/** One relay however it is spelled, or null for a relay a follow's list must not make this page dial: only public wss
 *  by hostname (no ws://, no IP literal of any form, no dotless name, localhost, .local or .onion), never a dead host
 *  (nos.lol is not one here: pool.js OUTBOX_REVIVED_HOSTS).
 *  The engine's outboxRelayKey. -> "wss://host[:port][/path]" or null */
export function outboxKey(raw) {
  let u
  try { u = new URL(String(raw ?? "").trim()) } catch { return null }
  if (u.protocol !== "wss:") return null
  const host = u.hostname.toLowerCase().replace(/\.$/, "")
  if (!host.includes(".") || IP_LITERAL.test(host) || host === "localhost" || /\.(local|onion|localhost|internal|lan|home\.arpa)$/.test(host)) return null
  const key = `wss://${host}${u.port ? `:${u.port}` : ""}${u.pathname.replace(/\/+$/, "")}`
  return isDead(key) && !isRevivedOutbox(key) ? null : key
}

/**
 * The extra relays to read and who to ask each for. `writeRelays`: Map pubkey -> their write relays. `feedRelays`: the
 * relays the feed already reads (yours): each one on a follow's list counts toward their OUTBOX_PER_FOLLOW. Greedy: the
 * relay reaching the most follows still short first, a follow no relay reaches yet counting double (ties by address),
 * until OUTBOX_EXTRA_RELAYS or nobody is short.
 * `avoid`: relay keys to leave out (failed or refused just now); a follow whose relays are all avoided counts as having
 * none reachable. `publicRelays`: when given (the user's "Also look on public relays"), the follows with no usable
 * list are asked of each of those that isn't yours already, past the cap.
 * -> Map url -> [pubkey] (sorted), with `noList`: the follows heard to have no usable list (not counting the ones whose
 *    list wasn't fetched), and `unreachable`: the ones whose every relay is avoided.
 */
export function outboxPlan(follows, writeRelays, feedRelays = [], maxExtra = OUTBOX_EXTRA_RELAYS, { avoid = new Set(), publicRelays = null, perFollow = OUTBOX_PER_FOLLOW } = {}) {
  const asked = new Set(feedRelays.map(outboxKey).filter(Boolean))
  const candidates = new Map() // key -> Set(pubkey)
  const short = new Map() // pubkey -> how many more relays they need
  const reached = new Map() // pubkey -> how many of their relays are read so far (yours, then picks)
  const noList = [], unreachable = []
  for (const pk of new Set(follows)) {
    if (!writeRelays.has(pk)) continue
    const keys = [...new Set((writeRelays.get(pk) ?? []).map(outboxKey).filter(Boolean))]
    if (!keys.length) { noList.push(pk); continue }
    const usable = keys.filter(k => !avoid.has(k))
    if (!usable.length) { unreachable.push(pk); continue }
    const need = Math.min(perFollow, usable.length) - usable.filter(k => asked.has(k)).length
    if (need <= 0) continue
    short.set(pk, need)
    reached.set(pk, usable.filter(k => asked.has(k)).length)
    for (const k of usable) {
      if (asked.has(k)) continue
      if (!candidates.has(k)) candidates.set(k, new Set())
      candidates.get(k).add(pk)
    }
  }
  const plan = new Map()
  while (plan.size < maxExtra) {
    let best = null, bestGain = 0
    for (const [k, authors] of candidates) {
      // A follow no relay reaches yet counts double: a first relay for someone beats a second one for someone else.
      let gain = 0
      for (const a of authors) if (short.get(a) > 0) gain += reached.get(a) ? 1 : 2
      if (gain && (gain > bestGain || (gain === bestGain && k < best))) { best = k; bestGain = gain }
    }
    if (!best) break
    const picked = [...candidates.get(best)].filter(a => short.get(a) > 0).sort()
    for (const a of picked) { short.set(a, short.get(a) - 1); reached.set(a, (reached.get(a) ?? 0) + 1) }
    candidates.delete(best)
    plan.set(best, picked)
  }
  const fallback = [...noList, ...unreachable].sort()
  if (publicRelays && fallback.length) {
    for (const k of publicRelays.map(outboxKey).filter(Boolean)) {
      if (asked.has(k) || avoid.has(k)) continue
      plan.set(k, [...new Set([...(plan.get(k) ?? []), ...fallback])].sort())
    }
  }
  return Object.assign(plan, { noList: noList.sort(), unreachable: unreachable.sort() })
}

/** The relays the Following feed reads besides the outbox plan: your read relays alone, no defaults on top. With none
 *  at all (a relay list not known yet) the defaults stand in, as they do for every read (pool.js relayLists). */
export const followingRelays = account => {
  const read = uniq(account?.relays?.read ?? [])
  return read.length ? read : DEFAULT_RELAYS
}

const storeKey = me => `nv-follow-outboxes:${me}`
// A follow found to have no usable list is asked again after this, not after the whole OUTBOX_LISTS_KEEP_MS: an
// answer of nothing is the one a flaky relay also gives (Tron, #2773).
export const OUTBOX_NONE_KEEP_MS = 3600_000

// Kept as { at, lists: { pubkey: [url] }, none: { pubkey: askedAt } }. A store from before `none` (an empty list in
// `lists`) reads as none since `at`. -> { at, lists: Map, none: Map } or null when missing or past the 24 h
function readKept(me, storage, now) {
  try {
    const kept = JSON.parse(storage?.getItem(storeKey(me)) ?? "null")
    if (!kept || typeof kept.at !== "number" || now - kept.at >= OUTBOX_LISTS_KEEP_MS || typeof kept.lists !== "object") return null
    const lists = new Map(), none = new Map()
    for (const [pk, v] of Object.entries(kept.lists)) if (Array.isArray(v)) v.length ? lists.set(pk, v) : none.set(pk, kept.at)
    for (const [pk, t] of Object.entries(kept.none ?? {})) if (typeof t === "number") none.set(pk, t)
    for (const [pk, t] of none) if (now - t >= OUTBOX_NONE_KEEP_MS || lists.has(pk)) none.delete(pk)
    return { at: kept.at, lists, none }
  } catch { return null }
}

/** The follows' write relays this browser kept for `me`, if under OUTBOX_LISTS_KEEP_MS old; a follow with no list is
 *  in it ([]) only for OUTBOX_NONE_KEEP_MS after they were asked. -> Map or null */
export function keptOutboxes(me, { storage = globalThis.localStorage, now = Date.now() } = {}) {
  const kept = readKept(me, storage, now)
  if (!kept) return null
  const out = new Map(kept.lists)
  for (const pk of kept.none.keys()) out.set(pk, [])
  return out
}

/** Keep the follows' write relays (KEEP_PER_FOLLOW each, usable ones only) for `me`, dated `at`. A follow whose list
 *  has nothing usable is kept as "none" since `noneAt.get(pk)` (or `now`). A full storage just isn't kept. */
export function keepOutboxes(me, lists, { storage = globalThis.localStorage, now = Date.now(), at = now, noneAt = new Map() } = {}) {
  const out = {}, none = {}
  for (const [pk, urls] of lists) {
    const usable = [...new Set((urls ?? []).map(outboxKey).filter(Boolean))].slice(0, KEEP_PER_FOLLOW)
    if (usable.length) out[pk] = usable
    else none[pk] = noneAt.get(pk) ?? now
  }
  try { storage?.setItem(storeKey(me), JSON.stringify({ at, lists: out, none })) } catch {}
}

/**
 * The Following feed's extra relays for `me`: the follows' write relays kept in this browser (24 h), the follows not
 * in them asked for (followOutboxes: Haven, then your relays and the index relays), then outboxPlan. A follow is kept
 * as having no list only when their ask brought back something (followOutboxes `heard`): one whose ask failed isn't
 * kept at all and is asked again on the next load. Never throws: a failed ask plans from what is known.
 * -> Map url -> [pubkey]
 */
export async function followingPlan({ me, vault, follows, relays, storage = globalThis.localStorage, now = Date.now(), fetch = followOutboxes, maxExtra = OUTBOX_EXTRA_RELAYS,
  avoid = avoidedRelays({ now }), publicFallback = publicFallbackOn() }) {
  const kept = readKept(me, storage, now)
  const lists = new Map(kept?.lists ?? []), noneAt = new Map(kept?.none ?? [])
  for (const pk of noneAt.keys()) lists.set(pk, [])
  const missing = [...new Set(follows)].filter(pk => !lists.has(pk))
  if (missing.length) {
    const heard = new Set()
    const got = await Promise.resolve(fetch({ vault, follows: missing, relays, heard })).catch(() => null)
    if (got) {
      let changed = false
      for (const pk of missing) {
        const urls = got.get(pk) ?? []
        if (urls.length) { lists.set(pk, urls); changed = true } else if (heard.has(pk)) { lists.set(pk, []); noneAt.set(pk, now); changed = true }
      }
      // Kept with the old date when only the new follows were asked: the 24 h are for the whole set.
      if (changed) keepOutboxes(me, lists, { storage, now, at: kept?.at ?? now, noneAt })
    }
  }
  const plan = outboxPlan(follows, lists, relays, maxExtra, { avoid, publicRelays: publicFallback ? DEFAULT_RELAYS : null })
  pool.allowOutboxRelays?.(plan.keys())
  return plan
}

/** The authors of `plan` (Map url -> [pubkey]) who are also in `part`, per relay; relays left with none dropped.
 *  For asking an extra relay about one group of follows at a time. -> [[url, [pubkey]]] */
export function planFor(plan, part) {
  const want = new Set(part)
  return [...(plan ?? new Map())].map(([url, authors]) => [url, authors.filter(a => want.has(a))]).filter(([, a]) => a.length)
}

// One plan per account and follow set this page: the Feed screen, its live watch and the first-run fill share it.
let held = null // { key, plan: Promise<Map> }
/** A short fingerprint of a list of strings, order-free (FNV-1a over the sorted list). */
function fingerprint(list) {
  let h = 0x811c9dc5
  for (const s of [...list].sort()) for (let i = 0; i <= s.length; i++) h = Math.imul(h ^ (i < s.length ? s.charCodeAt(i) : 10), 16777619)
  return `${list.length}.${(h >>> 0).toString(36)}`
}
/** followingPlan, worked out once for this account, follow set and relays (any follow added or dropped plans again),
 *  again each OUTBOX_NONE_KEEP_MS so a tab left open picks up lists that were missing or have aged out, again when a
 *  relay starts or stops being avoided (relay-health.js: its follows move to their next relay), and again when the
 *  public-relays setting changes. -> Promise<Map url -> [pubkey]>, never rejecting */
export function sharedFollowingPlan({ me, vault, follows, relays, now = Date.now(), avoid = avoidedRelays({ now }), publicFallback = publicFallbackOn(), ...opts }) {
  const key = `${me}|${fingerprint(follows)}|${[...relays].sort().join(",")}|${Math.floor(now / OUTBOX_NONE_KEEP_MS)}|${[...avoid].sort().join(",")}|${publicFallback ? 1 : 0}`
  if (held?.key !== key) held = { key, plan: followingPlan({ me, vault, follows, relays, now, avoid, publicFallback, ...opts }).catch(() => new Map()) }
  return held.plan
}
/** Forget the shared plan (tests; an account switch plans again anyway, its key differs). */
export const forgetSharedPlan = () => { held = null }
