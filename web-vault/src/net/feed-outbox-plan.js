// The Following feed reads each follow where they post (NIP-65 outbox model, web row W-O1): the follows' own write
// relays, not only yours. The same rule as iPhone/Mac FeedOutboxPlan.swift, Android FeedOutboxPlan.kt and the engine's
// feedOutboxPlan (haven-go/feedsync_outbox.go): a follow one of your relays already reaches adds nothing; the rest are
// covered greedily by at most OUTBOX_EXTRA_RELAYS extra relays, each asked only for the follows it was picked for. A
// follow with no relay list is read from your relays alone: there is no hidden fallback relay.
// The follows' write relays come from their kind 10002 (relay-suggestions.js followOutboxes) and are kept in this
// browser for OUTBOX_LISTS_KEEP_MS: Haven's /feed takes feed notes only, so the lists can't be kept there.
import { isDead, DEFAULT_RELAYS, uniq } from "./pool.js"
import { followOutboxes } from "./relay-suggestions.js"

export const OUTBOX_EXTRA_RELAYS = 8
export const OUTBOX_LISTS_KEEP_MS = 24 * 3600_000
// Write relays kept per follow: more than this is a list nobody else reads past either (plan §3: 2-4 is the norm).
const KEEP_PER_FOLLOW = 4
const IP_LITERAL = /^(\[.*\]|(0x[0-9a-f]+|\d+)(\.(0x[0-9a-f]+|\d+))*)$/i

/** One relay however it is spelled, or null for a relay a follow's list must not make this page dial: only public wss
 *  by hostname (no ws://, no IP literal of any form, no dotless name, localhost, .local or .onion), never a dead host.
 *  The engine's outboxRelayKey. -> "wss://host[:port][/path]" or null */
export function outboxKey(raw) {
  let u
  try { u = new URL(String(raw ?? "").trim()) } catch { return null }
  if (u.protocol !== "wss:") return null
  const host = u.hostname.toLowerCase().replace(/\.$/, "")
  if (!host.includes(".") || IP_LITERAL.test(host) || host === "localhost" || /\.(local|onion|localhost|internal|lan|home\.arpa)$/.test(host)) return null
  const key = `wss://${host}${u.port ? `:${u.port}` : ""}${u.pathname.replace(/\/+$/, "")}`
  return isDead(key) ? null : key
}

/**
 * The extra relays to read and who to ask each for. `writeRelays`: Map pubkey -> their write relays. `feedRelays`:
 * the relays the feed already reads (yours); a follow writing to one of them is covered. Greedy: the relay reaching
 * the most follows not yet covered first (ties by address), until OUTBOX_EXTRA_RELAYS or nobody is left. Each follow
 * is under the first pick that reached them. -> Map url -> [pubkey] (sorted)
 */
export function outboxPlan(follows, writeRelays, feedRelays = [], maxExtra = OUTBOX_EXTRA_RELAYS) {
  const asked = new Set(feedRelays.map(outboxKey).filter(Boolean))
  const candidates = new Map() // key -> Set(pubkey)
  for (const pk of new Set(follows)) {
    const usable = [...new Set((writeRelays.get(pk) ?? []).map(outboxKey).filter(Boolean))]
    if (!usable.length || usable.some(k => asked.has(k))) continue
    for (const k of usable) {
      if (!candidates.has(k)) candidates.set(k, new Set())
      candidates.get(k).add(pk)
    }
  }
  const plan = new Map(), covered = new Set()
  while (plan.size < maxExtra) {
    let best = null, bestGain = 0
    for (const [k, authors] of candidates) {
      let gain = 0
      for (const a of authors) if (!covered.has(a)) gain++
      if (gain && (gain > bestGain || (gain === bestGain && k < best))) { best = k; bestGain = gain }
    }
    if (!best) break
    const picked = [...candidates.get(best)].filter(a => !covered.has(a)).sort()
    picked.forEach(a => covered.add(a))
    candidates.delete(best)
    plan.set(best, picked)
  }
  return plan
}

/** The relays the Following feed reads besides the outbox plan: your read relays alone, no defaults on top. With none
 *  at all (a relay list not known yet) the defaults stand in, as they do for every read (pool.js relayLists). */
export const followingRelays = account => {
  const read = uniq(account?.relays?.read ?? [])
  return read.length ? read : DEFAULT_RELAYS
}

const storeKey = me => `nv-follow-outboxes:${me}`

/** The follows' write relays this browser kept for `me`, if under OUTBOX_LISTS_KEEP_MS old. -> Map or null */
export function keptOutboxes(me, { storage = globalThis.localStorage, now = Date.now() } = {}) {
  try {
    const kept = JSON.parse(storage?.getItem(storeKey(me)) ?? "null")
    if (!kept || typeof kept.at !== "number" || now - kept.at >= OUTBOX_LISTS_KEEP_MS || typeof kept.lists !== "object") return null
    return new Map(Object.entries(kept.lists).filter(([, v]) => Array.isArray(v)))
  } catch { return null }
}

/** Keep the follows' write relays (KEEP_PER_FOLLOW each, usable ones only) for `me`. A full storage just isn't kept. */
export function keepOutboxes(me, lists, { storage = globalThis.localStorage, now = Date.now() } = {}) {
  const out = {}
  for (const [pk, urls] of lists) {
    const usable = [...new Set((urls ?? []).map(outboxKey).filter(Boolean))].slice(0, KEEP_PER_FOLLOW)
    out[pk] = usable // [] too: "asked, no list", so the next load doesn't ask again for 24 h
  }
  try { storage?.setItem(storeKey(me), JSON.stringify({ at: now, lists: out })) } catch {}
}

/**
 * The Following feed's extra relays for `me`: the follows' write relays kept in this browser (24 h), the follows not
 * in them asked for (followOutboxes: Haven, then your relays and the index relays), then outboxPlan. Never throws:
 * a failed ask plans from what is known. -> Map url -> [pubkey]
 */
export async function followingPlan({ me, vault, follows, relays, storage = globalThis.localStorage, now = Date.now(), fetch = followOutboxes, maxExtra = OUTBOX_EXTRA_RELAYS }) {
  const kept = keptOutboxes(me, { storage, now })
  const lists = new Map(kept ?? [])
  const missing = [...new Set(follows)].filter(pk => !lists.has(pk))
  if (missing.length) {
    const got = await Promise.resolve(fetch({ vault, follows: missing, relays })).catch(() => null)
    if (got) {
      for (const pk of missing) lists.set(pk, got.get(pk) ?? [])
      // Kept with the old date when only the new follows were asked: the 24 h are for the whole set.
      keepOutboxes(me, lists, { storage, now: kept ? keptAt(me, storage) ?? now : now })
    }
  }
  return outboxPlan(follows, lists, relays, maxExtra)
}

function keptAt(me, storage) {
  try { return JSON.parse(storage?.getItem(storeKey(me)) ?? "null")?.at ?? null } catch { return null }
}

/** The authors of `plan` (Map url -> [pubkey]) who are also in `part`, per relay; relays left with none dropped.
 *  For asking an extra relay about one group of follows at a time. -> [[url, [pubkey]]] */
export function planFor(plan, part) {
  const want = new Set(part)
  return [...(plan ?? new Map())].map(([url, authors]) => [url, authors.filter(a => want.has(a))]).filter(([, a]) => a.length)
}

// One plan per account and follow set this page: the Feed screen, its live watch and the first-run fill share it.
let held = null // { key, plan: Promise<Map> }
/** followingPlan, worked out once for this account and follow set (a follow added or dropped plans again).
 *  -> Promise<Map url -> [pubkey]>, never rejecting */
export function sharedFollowingPlan({ me, vault, follows, relays, ...opts }) {
  const key = `${me}|${follows.length}|${follows[0] ?? ""}|${follows.at(-1) ?? ""}|${[...relays].sort().join(",")}`
  if (held?.key !== key) held = { key, plan: followingPlan({ me, vault, follows, relays, ...opts }).catch(() => new Map()) }
  return held.plan
}
/** Forget the shared plan (tests; an account switch plans again anyway, its key differs). */
export const forgetSharedPlan = () => { held = null }
