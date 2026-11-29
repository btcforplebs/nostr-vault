// The outbox model's other half (NIP-65): a reply, mention, reaction, repost, quote or poll vote also goes to the
// INBOX relays (kind 10002 read relays) of the people it tags, so they see it even when they never read the sender's
// relays. Your own copy still goes to your own write relays first (publishRelays); this is an extra copy, sent in the
// background, and its answers never decide whether a post "went out".
// Caps are the plan's (RESEARCH/NV_OUTBOX_MODEL_PLAN_2026_11_29.md §3), the same on iPhone/Mac and Android
// (A-O1/D-O1): 3 inbox relays a person, 12 people a post, wait at most 3 s for a list we don't have yet and then
// send without it, keep someone's list 24 h before asking again.
import { pool, isDead, uniq, PROFILE_RELAYS } from "./pool.js"
import { isPublicRelay } from "./never-connect.js"

const HEX64 = /^[0-9a-f]{64}$/
/** Kinds whose p tags name people who should get a copy: notes (replies, quotes, mentions), reposts (6, 16),
 *  reactions (7), poll votes (1018), polls (1068) and comments (1111). Lists, profiles, deletions, articles and
 *  DMs never (DMs have their own inbox, dms.js). */
export const INBOX_KINDS = new Set([1, 6, 7, 16, 1018, 1068, 1111])
export const INBOX_RELAYS_PER_PERSON = 3
export const INBOX_PEOPLE_PER_POST = 12
export const INBOX_LIST_WAIT_MS = 3000
export const INBOX_LIST_KEEP_MS = 24 * 3600_000
// A person with no list found: not asked again for this long, so a run of likes doesn't ask the index every time.
export const INBOX_MISS_KEEP_MS = 10 * 60_000

const norm = url => String(url ?? "").trim().replace(/\/+$/, "")
const key = url => norm(url).toLowerCase()

/** The people `event` tags who should get a copy: its p tags in order, once each, never the author (you), at most
 *  INBOX_PEOPLE_PER_POST. Empty for a kind not in INBOX_KINDS. */
export function taggedPeople(event) {
  if (!INBOX_KINDS.has(event?.kind)) return []
  const out = []
  for (const t of event.tags ?? []) {
    const pk = t[0] === "p" ? String(t[1] ?? "").toLowerCase() : ""
    if (!HEX64.test(pk) || pk === event.pubkey || out.includes(pk)) continue
    out.push(pk)
    if (out.length >= INBOX_PEOPLE_PER_POST) break
  }
  return out
}

/** A kind 10002's inbox relays (r tags without a "write" marker): public wss:// only (never ws://, loopback, LAN,
 *  .onion: someone else's private relay isn't reachable or meant for us), dead hosts dropped, once each, at most
 *  INBOX_RELAYS_PER_PERSON in the list's own order. */
export function inboxesOf(ev) {
  const out = []
  for (const t of ev?.tags ?? []) {
    if (t[0] !== "r" || t[2] === "write" || typeof t[1] !== "string") continue
    const url = norm(t[1])
    if (!isPublicRelay(url) || isDead(url) || out.some(u => key(u) === key(url))) continue
    out.push(url)
    if (out.length >= INBOX_RELAYS_PER_PERSON) break
  }
  return out
}

/** The ids a kind 5 asks to delete (its e tags), once each. */
const deletedIds = event => uniq((event?.tags ?? []).filter(t => t[0] === "e" && HEX64.test(t[1] ?? "")).map(t => t[1]))

/** Who a deletion must reach: everyone the deleted events tagged, so an Unlike or Delete lands on the same inboxes as
 *  the like or reply did (Tron, #2762). Only the deletion's own author's events count, only ids it names, at most
 *  INBOX_PEOPLE_PER_POST. `deleted`: the events themselves (Haven's outbox copies, or what the caller holds). */
export function deletionPeople(event, deleted = []) {
  if (event?.kind !== 5) return []
  const ids = new Set(deletedIds(event))
  const out = []
  for (const ev of deleted) {
    if (ev?.pubkey !== event.pubkey || (ev.id && !ids.has(ev.id))) continue
    for (const pk of taggedPeople(ev)) {
      if (out.includes(pk)) continue
      out.push(pk)
      if (out.length >= INBOX_PEOPLE_PER_POST) return out
    }
  }
  return out
}

/** The relays to send `event`'s extra copies to: every tagged person's inboxes (`people`, taggedPeople by default),
 *  minus the relays it already went to (`sentTo`, your own write relays). `lists`: Map pubkey -> inbox urls (people
 *  with no known list are skipped). -> [{ url, people: [pubkey] }] */
export function inboxTargets(event, lists, sentTo = [], people = taggedPeople(event)) {
  const already = new Set(sentTo.map(key))
  const byUrl = new Map()
  for (const pk of people) {
    for (const url of lists.get(pk) ?? []) {
      if (already.has(key(url))) continue
      const k = key(url)
      if (!byUrl.has(k)) byUrl.set(k, { url, people: [] })
      byUrl.get(k).people.push(pk)
    }
  }
  return [...byUrl.values()]
}

// pubkey -> { urls, at, created_at }: lists found this session (urls [] = asked, none found).
const lists = new Map()
/** Forget every list held (tests). Lists are public data, so an account switch keeps them. */
export const forgetInboxLists = () => lists.clear()

const newestPer = (events, want) => {
  const best = new Map()
  for (const e of events ?? []) {
    if (e?.kind !== 10002 || !want.has(e.pubkey)) continue
    const had = best.get(e.pubkey)
    if (!had || e.created_at > had.created_at) best.set(e.pubkey, e)
  }
  return best
}

/** A kind 10002's outbox relays (r tags without a "read" marker), on the same terms as inboxesOf. */
export function outboxesOf(ev) {
  const out = []
  for (const t of ev?.tags ?? []) {
    if (t[0] !== "r" || t[2] === "read" || typeof t[1] !== "string") continue
    const url = norm(t[1])
    if (!isPublicRelay(url) || isDead(url) || out.some(u => key(u) === key(url))) continue
    out.push(url)
    if (out.length >= INBOX_RELAYS_PER_PERSON) break
  }
  return out
}

/**
 * Each person's relay list: what this session already holds (under 24 h old; a miss 10 min), then Haven's /feed (feed
 * sync keeps follows' kind 10002 there), then one ask to the index relays and `relays` that waits at most `wait` ms.
 * -> Map pubkey -> { inbox: [url], outbox: [url] } (only people whose list was found)
 */
export async function relayListsFor(pubkeys, { vault, relays = [], wait = INBOX_LIST_WAIT_MS, now = Date.now(), query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const want = uniq(pubkeys)
  const found = pk => (lists.get(pk)?.created_at ?? 0) > 0
  const fresh = pk => {
    const held = lists.get(pk)
    return held && now - held.at < (found(pk) ? INBOX_LIST_KEEP_MS : INBOX_MISS_KEEP_MS)
  }
  const keep = (pk, ev) => {
    const held = lists.get(pk)
    // A newer list wins; an older copy (a stale /feed one) never replaces one this session saw.
    if (held?.created_at > ev.created_at) return
    lists.set(pk, { inbox: inboxesOf(ev), outbox: outboxesOf(ev), at: now, created_at: ev.created_at })
  }
  let missing = want.filter(pk => !fresh(pk))
  if (missing.length && vault?.feed) {
    const saved = await Promise.resolve(vault.feed.query({ kinds: [10002], authors: missing })).catch(() => [])
    // Haven's copy stands for this session; it is replaced once the 24 h are up and the network has a newer one.
    for (const [pk, ev] of newestPer(saved, new Set(missing))) keep(pk, ev)
    missing = missing.filter(pk => !fresh(pk))
  }
  if (missing.length) {
    const ask = uniq([...PROFILE_RELAYS, ...relays.map(norm)]).filter(u => isPublicRelay(u) && !isDead(u))
    const got = ask.length ? await Promise.resolve(query(ask, { kinds: [10002], authors: missing }, { maxWait: wait })).catch(() => []) : []
    const best = newestPer(got, new Set(missing))
    for (const pk of missing) {
      if (best.has(pk)) keep(pk, best.get(pk))
      else if (!found(pk)) lists.set(pk, { inbox: [], outbox: [], at: now, created_at: 0 })
    }
  }
  const out = new Map()
  for (const pk of want) if (found(pk)) { const { inbox, outbox } = lists.get(pk); out.set(pk, { inbox, outbox }) }
  return out
}

/** Each person's inbox relays (relayListsFor). -> Map pubkey -> [url] (only people with at least one inbox) */
export async function inboxListsFor(pubkeys, opts) {
  const out = new Map()
  for (const [pk, l] of await relayListsFor(pubkeys, opts)) if (l.inbox.length) out.set(pk, l.inbox)
  return out
}

/** Each person's first outbox relay, the relay hint a tag naming them or their note carries (relayListsFor).
 *  -> Map pubkey -> url (only people with an outbox) */
export async function outboxHintsFor(pubkeys, opts) {
  const out = new Map()
  for (const [pk, l] of await relayListsFor(pubkeys, opts)) if (l.outbox.length) out.set(pk, l.outbox[0])
  return out
}

// Where sendToInboxes, the thread screen (thread.js) and the relay hints (relay-hints.js) find lists. Tests of the
// publish paths that aren't about these swap them for ones that ask no relay (setInboxLookup), so a stubbed publish
// never opens a real socket for a list.
let defaultLookup = inboxListsFor, defaultHints = outboxHintsFor
/** Replace the inbox lookup (null puts inboxListsFor back); `hints` likewise for the relay hints, which a swapped inbox
 *  lookup also turns off unless given. For tests. */
export const setInboxLookup = (f, hints) => {
  defaultLookup = f ?? inboxListsFor
  defaultHints = hints ?? (f ? async () => new Map() : outboxHintsFor)
}
/** The lookup in use (inboxListsFor unless a test swapped it): the thread screen reads authors' inboxes through it. */
export const lookupInboxes = (...a) => defaultLookup(...a)
/** The hint lookup in use (outboxHintsFor unless a test swapped it). */
export const lookupHints = (...a) => defaultHints(...a)

/**
 * Send a signed `event` to the inboxes of the people it tags, past the relays it already went to (`sentTo`). Never
 * throws and never holds the caller: run it only once at least one of your network relays took the event (a note the
 * composer still shows as unsent must not already sit on someone's inbox). Nothing to do (no one tagged, a kind that
 * isn't delivered, nobody's list known) -> [].
 * A kind 5 goes where the events it deletes went: `deleted` (events the caller holds) plus Haven's outbox copies of
 * its e ids.
 * Nothing goes out when none of `sentTo` is a public relay: someone who writes only to their own private relays (LAN,
 * ws://, .onion) hasn't published, so no copy of theirs lands on a public inbox.
 * -> [{ url, ok, message, people }]
 */
export async function sendToInboxes(event, { vault, relays = [], sentTo = [], deleted = [], lookup = (...a) => defaultLookup(...a), publish = (urls, ev) => pool.publish(urls, ev) } = {}) {
  try {
    if (!sentTo.some(u => isPublicRelay(norm(u)))) return []
    let people = taggedPeople(event)
    if (event?.kind === 5) {
      const ids = deletedIds(event)
      const kept = ids.length && vault?.outbox
        ? await Promise.resolve(vault.outbox.query({ ids, authors: [event.pubkey] })).catch(() => []) : []
      people = deletionPeople(event, [...deleted, ...(kept ?? [])])
    }
    if (!people.length) return []
    const targets = inboxTargets(event, await lookup(people, { vault, relays }), sentTo, people)
    if (!targets.length) return []
    const results = await Promise.allSettled(publish(targets.map(t => t.url), event))
    return results.map((r, i) => ({
      url: targets[i].url, people: targets[i].people, ok: r.status === "fulfilled",
      message: r.status === "fulfilled" ? r.value : String(r.reason?.message ?? r.reason),
    }))
  } catch {
    return []
  }
}
