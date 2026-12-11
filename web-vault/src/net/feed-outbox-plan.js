// The Following feed reads each follow where they post (NIP-65 outbox model, web row W-O1): the follows' own write
// relays, not only yours. The shared rule (Following missing-notes fix, Logen 6b349b81 / a2e2e9de; iPhone/Mac
// FeedOutboxPlan.swift, Android FeedOutboxPlan.kt, the engine's feedOutboxPlan; docs/relay-loading/vectors.json
// "router.posts"): each follow is read from OUTBOX_PER_FOLLOW of their own write relays. One of yours on their list
// counts as one; the rest are covered greedily by at most OUTBOX_EXTRA_RELAYS extra relays, each asked only for the
// follows it was picked for (planner.js postsPlan). A relay that just failed or refused (relay-health.js) is left out
// and its follows go to their next relay. A follow with no relay list is read from your relays alone, unless the user
// turned on "Also look on public relays" (public-fallback.js): then from DEFAULT_RELAYS too.
// The follows' write relays come from the one relay directory (relay-directory.js, lane W-L): no list cache of its own.
import { isDead, isRevivedOutbox, pool, DEFAULT_RELAYS, uniq } from "./pool.js"
import { avoidedRelays } from "./relay-health.js"
import { publicFallbackOn } from "./public-fallback.js"
import { relayDirectory, relayKey, setDirectoryReadRelays } from "./relay-directory.js"
import { postsPlan, usable } from "./planner.js"

export const OUTBOX_EXTRA_RELAYS = 20
/** How many of each follow's own write relays the feed reads them from (Gossip/Amethyst do the same). */
export const OUTBOX_PER_FOLLOW = 2
/** How often a tab left open plans again (a follow with no list is asked again after the directory's hour). */
export const OUTBOX_NONE_KEEP_MS = 3600_000

/** Dead here: DEAD_RELAY_HOSTS less the ones the outbox plan may still pick (nos.lol: pool.js OUTBOX_REVIVED_HOSTS). */
const outboxDead = key => isDead(key) && !isRevivedOutbox(key)

/** One relay however it is spelled, or null for a relay a follow's list must not make this page dial
 *  (relay-directory.js relayKey: only public wss by hostname), never a dead host (nos.lol is not one here).
 *  -> "wss://host[:port][/path]" or null */
export function outboxKey(raw) {
  const key = relayKey(raw)
  return key && !outboxDead(key) ? key : null
}

/**
 * The extra relays to read and who to ask each for (planner.js postsPlan, the shared rule). `writeRelays`: Map pubkey
 * -> their write relays; a follow not in it (their list wasn't fetched) is left out, one whose list names nothing
 * usable counts as having none. `feedRelays`: the relays the feed already reads (yours). `avoid`: relay keys to leave
 * out (failed or refused just now); a follow whose relays are all avoided is `unreachable`. `publicRelays`: when given
 * (the user's "Also look on public relays"), the follows with no usable list or none reachable are asked of each of
 * those that isn't yours already, past the cap.
 * -> Map url -> [pubkey] (sorted), with `noList` and `unreachable`
 */
export function outboxPlan(follows, writeRelays, feedRelays = [], maxExtra = OUTBOX_EXTRA_RELAYS, { avoid = new Set(), publicRelays = null, perFollow = OUTBOX_PER_FOLLOW } = {}) {
  const known = [...new Set(follows)].filter(pk => writeRelays.has(pk))
  const lists = new Map(known.map(pk => [pk, usable(writeRelays.get(pk), { dead: outboxDead }).length ? writeRelays.get(pk) : null]))
  const p = postsPlan(known, lists, feedRelays, { coverage: perFollow, maxExtra, unavailable: [...avoid], dead: outboxDead })
  const plan = new Map(p.extra)
  const fallback = [...p.noList, ...p.unreached].sort()
  if (publicRelays && fallback.length) {
    const skip = new Set([...usable(feedRelays, { dead: outboxDead }), ...avoid])
    for (const k of usable(publicRelays, { dead: outboxDead, skip })) plan.set(k, uniq([...(plan.get(k) ?? []), ...fallback]).sort())
  }
  return Object.assign(plan, { noList: p.noList, unreachable: p.unreached })
}

/** The relays the Following feed reads besides the outbox plan: your read relays alone, no defaults on top. With none
 *  at all (a relay list not known yet) the defaults stand in, as they do for every read (pool.js relayLists). */
export const followingRelays = account => {
  const read = uniq(account?.relays?.read ?? [])
  return read.length ? read : DEFAULT_RELAYS
}

/**
 * The Following feed's extra relays for `me`: the follows' write relays from the relay directory (held ones at once,
 * missing ones asked in one batch to your read relays and the index relays), then outboxPlan. A follow whose ask
 * failed has no entry and is left out of the plan until the next load asks again (#2773). Never throws.
 * -> Map url -> [pubkey]
 */
export async function followingPlan({ me, follows, relays, directory = relayDirectory, storage = globalThis.localStorage, maxExtra = OUTBOX_EXTRA_RELAYS,
  now = Date.now(), avoid = avoidedRelays({ now }), publicFallback = publicFallbackOn() }) {
  if (directory === relayDirectory) setDirectoryReadRelays(relays)
  // The lists this browser kept per account before the directory: the directory holds them now.
  try { storage?.removeItem?.(`nv-follow-outboxes:${me}`) } catch {}
  const held = await directory.get(follows, { retryMisses: true }).catch(() => new Map())
  // A "miss" (an ask that brought nothing back) isn't "no list": left out, asked again next load (#2773).
  const lists = new Map([...held].filter(([, e]) => e.status !== "miss").map(([pk, e]) => [pk, e.status === "list" ? (e.write ?? []) : []]))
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
