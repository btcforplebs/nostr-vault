// The outbox model's other half (NIP-65): a reply, mention, reaction, repost, quote or poll vote also goes to the
// INBOX relays (kind 10002 read relays) of the people it tags, so they see it even when they never read the sender's
// relays. Your own copy still goes to your own write relays first (publishRelays); this is an extra copy, sent in the
// background, and its answers never decide whether a post "went out".
// Caps are the plan's (RESEARCH/NV_OUTBOX_MODEL_PLAN_2026_11_29.md §3), the same on iPhone/Mac and Android
// (A-O1/D-O1): 3 inbox relays a person, 12 people a post, wait at most 3 s for a list we don't have yet and then
// send without it, keep someone's list 24 h before asking again.
import { pool, isDead, uniq } from "./pool.js"
import { isPublicRelay } from "./never-connect.js"
import { RelayDirectory, relayDirectory, setDirectoryReadRelays } from "./relay-directory.js"
import { usable } from "./planner.js"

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

// Lists come from the one relay directory (relay-directory.js, lane W-L). Tests that hand in their own `query` get a
// directory of their own over it (kept per query, so their second call is answered from it).
const testDirs = new Map() // query -> { dir, clock }
/** Forget every list held (tests). Lists are public data, so an account switch keeps them. */
export const forgetInboxLists = () => { testDirs.clear(); relayDirectory.clear() }

function directoryFor(query, now) {
  if (!query) return relayDirectory
  if (!testDirs.has(query)) {
    const clock = { t: now }
    testDirs.set(query, { clock, dir: new RelayDirectory({ query, storage: null, now: () => clock.t }) })
  }
  const held = testDirs.get(query)
  held.clock.t = now
  return held.dir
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

const sleep = ms => new Promise(r => setTimeout(r, ms))
/** The first INBOX_RELAYS_PER_PERSON public, live relays of a directory list. */
const firstOf = urls => usable(urls, { notes: false }).filter(u => isPublicRelay(u)).slice(0, INBOX_RELAYS_PER_PERSON)

/**
 * Each person's relay list from the relay directory: held ones at once, the rest asked in its next batch (your read
 * relays, `relays` when the directory has none yet, and the index relays), waiting at most `wait` ms; a slower answer
 * is still filed for next time. -> Map pubkey -> { inbox: [url], outbox: [url] } (only people whose 10002 is known)
 */
export async function relayListsFor(pubkeys, { relays = [], wait = INBOX_LIST_WAIT_MS, now = Date.now(), query = null } = {}) {
  const want = uniq(pubkeys)
  const dir = directoryFor(query, now)
  if (dir === relayDirectory && relays.length) setDirectoryReadRelays(relays, { ifNone: true })
  if (query && relays.length) dir.ownRead = () => relays
  const got = await Promise.race([dir.get(want), sleep(wait).then(() => null)]).catch(() => null)
  const out = new Map()
  for (const pk of want) {
    const e = got?.get(pk) ?? dir.peek(pk)
    if (e?.status === "list" && e.write) out.set(pk, { inbox: firstOf(e.read), outbox: firstOf(e.write) })
  }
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
