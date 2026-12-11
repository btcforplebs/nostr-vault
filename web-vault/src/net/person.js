// Someone else's profile: their relay list, follow list and notes. Notes come from their NIP-65 write relays (where
// they publish). They are kept in memory here, not in Haven: /feed is the Following feed's store, and opening a
// stranger's profile mustn't fill it. The screen reads Haven /feed (what feed sync saved, for people you follow)
// merged with this memory. Also both profiles' Tagged tab (notes by others that tag them) and your own profile's
// older pages, which go into Haven's outbox as syncOwn's do.
import { pool, relayLists, DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "./pool.js"
import { normalizeURL } from "nostr-tools/utils"
import { newestList } from "./follows.js"
import { nprofileEncode } from "nostr-tools/nip19"
import { peopleStore } from "./people-store.js"
import { clip, fillGap, liveRelays, pageRelays } from "./person-pages.js"
import { relayDirectory, directoryReadRelays, INDEXERS } from "./relay-directory.js"
import { publicFallbackOn } from "./public-fallback.js"

// Profile reads go where the Router sends them (relay loading plan, lane W-L): your read relays plus their own write
// relays, never DEFAULT_RELAYS on top. The defaults stand in only while this page doesn't know your read relays yet
// (the directory learns them from the Following plan at boot), and for a person with no list when the user turned
// on "Also look on public relays".
const ownRead = () => { const r = directoryReadRelays(); return r.length ? r : DEFAULT_RELAYS }
/** Their read and write relays from their 10002 (pool.js relayLists); with no usable list, your read relays. */
function personRelays(list) {
  const r = relayLists(list)
  if (r.listed.length) return r
  const fill = uniq([...ownRead(), ...(publicFallbackOn() ? DEFAULT_RELAYS : [])])
  return { read: list && r.read !== DEFAULT_RELAYS ? r.read : fill, write: fill, listed: r.listed }
}

export const PERSON_PAGE = 50
/** The kinds the note tabs are filled from: notes and reposts (ProfileFeedLoader asks for 1, 6, 30023 and polls;
 *  articles come from their own fetch). */
export const NOTE_KINDS = [1, 6]
// Notes fetched per profile, for the profiles opened most recently; the oldest profile is dropped past this.
const KEEP_PROFILES = 10
const fetched = new Map() // pubkey -> Map(id -> event)
// Where other people's notes and lists are kept across page loads (net/people-store.js); tests swap it.
let people = () => peopleStore()
export const setPeopleStore = s => { people = s ? () => s : () => peopleStore() }
/** How long after a profile's notes last changed they are written to the people store (one write per burst). */
export const KEEP_WRITE_MS = 1000
const writes = new Map() // pubkey -> timer
function keepLater(pubkey) {
  clearTimeout(writes.get(pubkey))
  writes.set(pubkey, setTimeout(() => {
    writes.delete(pubkey)
    const have = fetched.get(pubkey)
    if (have?.size) people().put(pubkey, { notes: [...have.values()] })
  }, KEEP_WRITE_MS))
}
function remember(pubkey, evs, { write = true } = {}) {
  if (write && evs.length) keepLater(pubkey)
  const have = fetched.get(pubkey) ?? new Map()
  fetched.delete(pubkey)
  fetched.set(pubkey, have)
  for (const ev of evs) have.set(ev.id, ev)
  while (fetched.size > KEEP_PROFILES) fetched.delete(fetched.keys().next().value)
}
const newest = evs => evs.reduce((a, e) => (!a || e.created_at > a.created_at ? e : a), undefined)

/** How long a 10002 that has come back waits for a newer copy from another relay before the lists are used. */
export const LIST_GRACE_MS = 250
// pubkey -> { relays, contacts, found }: the newest lists heard for the profiles opened most recently.
const keptLists = new Map()
function keepLists(pubkey, l) {
  keptLists.delete(pubkey)
  keptLists.set(pubkey, l)
  while (keptLists.size > KEEP_PROFILES * 5) keptLists.delete(keptLists.keys().next().value)
  // Kept across page loads too (net/people-store.js), without the `fresh` promise.
  people().put(pubkey, { lists: { relays: l.relays, contacts: l.contacts, found: l.found } })
}
/** For tests: forget the kept lists and notes, and which profiles were read back from the people store. */
export const forgetLists = () => { keptLists.clear(); hydrated.clear(); fetched.clear(); for (const t of writes.values()) clearTimeout(t); writes.clear() }
// The profiles whose kept notes have been read back from the people store this page load (once each).
const hydrated = new Set()

/**
 * A one-shot ask that answers as soon as `enough(events)` has held for `grace` ms, instead of waiting for every relay
 * to answer or time out (one relay that never sends EOSE held a profile's notes for the full 6 s, profile-load audit
 * 2026-12-07 #1). It still ends at EOSE from all of them or `maxWait`. The rest of the answers keep coming in after it
 * resolved: `early()` is called when it answers ahead of the end, and `rest(events)` gets them all once the ask really
 * ends. -> the events heard by then
 */
export function askUntil(relays, filter, { maxWait, grace = LIST_GRACE_MS, enough, rest, early, subscribe = (r, f, p) => pool.subscribeEose(r, f, p) } = {}) {
  return new Promise(resolve => {
    const events = []
    let answered = false, timer = null
    const answer = () => { if (!answered) { answered = true; resolve(events.slice()) } }
    subscribe(relays, filter, {
      maxWait,
      onevent(ev) { events.push(ev); if (!answered && !timer && enough(events)) timer = setTimeout(() => { early?.(); answer() }, grace) },
      onclose() { clearTimeout(timer); if (answered) rest?.(events); else answer() },
    })
  })
}

/** Their kind 10002 and kind 3 from the user's read relays and the index relays. The first 10002 back (plus
 *  LIST_GRACE_MS for a newer one) is enough: the slowest relay isn't waited on. When no 10002 comes back (a busy
 *  relay, a socket slot not free in time), asked once more before falling back to the defaults: their notes live on
 *  their write relays, and a stranger's often aren't on the defaults at all (2 of 10, Tara's probe 2026-10-31).
 *  Lists heard before are used at once and asked again behind them (`fresh`). A kind 3 that comes back after the
 *  answer arrives through `fresh` too.
 *  -> { relays: {read, write}, contacts, found, fresh? } (found: a 10002 came back; fresh: a promise of newer lists) */
export async function fetchPersonLists(pubkey, hintRelays, { query, kept = true } = {}) {
  // One ask for both lists (kind 3 is no relay list, so the directory doesn't fetch it): the hints and the index
  // relays, not DEFAULT_RELAYS. Their 10002 is filed in the relay directory for every other screen.
  const relays = uniq([...hintRelays, ...PROFILE_RELAYS, ...INDEXERS])
  const filter = { kinds: [3, 10002], authors: [pubkey] }
  const theirs = evs => evs.filter(e => e.pubkey === pubkey)
  const has10002 = evs => evs.some(e => e.pubkey === pubkey && e.kind === 10002)
  const build = mine => {
    const lists = mine.filter(e => e.kind === 10002)
    relayDirectory.file(lists)
    const list = newest(lists)
    return { relays: personRelays(list), contacts: newestList(mine, pubkey), found: !!list }
  }
  let restOf, early = false
  const late = new Promise(r => { restOf = r }) // every answer, once an ask that answered early has really ended
  const ask = (maxWait) => query
    ? query(relays, filter, { maxWait })
    : askUntil(relays, filter, { maxWait, enough: has10002, rest: restOf, early: () => { early = true } })
  // `before`: lists already held; their kind 3 stands in until a newer one comes back, never replaced by nothing.
  const load = async before => {
    let mine = theirs(await ask(6000))
    if (!has10002(mine)) mine = [...mine, ...theirs(await ask(8000).catch(() => []))]
    let l = build(mine)
    if (l.contacts === undefined && before?.contacts !== undefined) l = { ...l, contacts: before.contacts }
    if (l.found) keepLists(pubkey, l)
    return { l, mine }
  }
  // The kind 3 hadn't come back when the 10002 had: it arrives once the ask ends.
  const withLate = (l, mine) => late.then(all => {
    const contacts = newestList(theirs([...mine, ...all]), pubkey)
    if (contacts === undefined) return l
    const next = { ...l, contacts }
    keepLists(pubkey, next)
    return next
  })
  // In memory this page load, else kept from an earlier one (net/people-store.js).
  const held = kept ? keptLists.get(pubkey) ?? await keptBefore(pubkey) : undefined
  if (held) {
    // Asked again behind the kept lists; whoever listens hears the newer ones.
    const fresh = load(held).then(({ l, mine }) => (!l.found ? held : early && newestList(mine, pubkey) === undefined ? withLate(l, mine) : l)).catch(() => held)
    return { ...held, fresh }
  }
  const { l, mine } = await load()
  if (l.contacts !== undefined || !early) return l
  return { ...l, fresh: withLate(l, mine) }
}

/** Lists kept by an earlier page load that found a 10002, held in memory from then on. -> lists or undefined */
async function keptBefore(pubkey) {
  const lists = (await people().get(pubkey).catch(() => null))?.lists
  if (!lists?.found) return undefined
  keptLists.set(pubkey, lists)
  return lists
}

/** Their notes and reposts from Haven /feed and from what this page fetched, newest first, once each. The first read
 *  of a profile in a page load also brings back the notes kept by an earlier one (net/people-store.js). */
export async function readPersonNotes(vault, pubkey, { limit = PERSON_PAGE, until } = {}) {
  if (!hydrated.has(pubkey)) {
    hydrated.add(pubkey)
    const notes = (await people().get(pubkey).catch(() => null))?.notes
    if (notes?.length) remember(pubkey, notes.filter(e => e?.pubkey === pubkey && NOTE_KINDS.includes(e.kind)), { write: false })
  }
  const saved = await vault.feed.query({ kinds: NOTE_KINDS, authors: [pubkey], limit, ...(until ? { until } : {}) })
  const byId = new Map()
  for (const ev of [...saved, ...(fetched.get(pubkey)?.values() ?? [])])
    if (ev.pubkey === pubkey && NOTE_KINDS.includes(ev.kind) && (!until || ev.created_at <= until)) byId.set(ev.id, ev)
  return [...byId.values()].sort((a, b) => b.created_at - a.created_at).slice(0, limit)
}

/** One page of their notes and reposts (at or before `until`, if set) from their write relays and, unless `defaults`
 *  is false, your read relays, kept in memory. With `cursors` (net/person-pages.js) each relay is asked on its own,
 *  at or before its own point (`until` is not used; `since`: no further back), and its point moved on.
 *  -> how many the network had */
export async function syncPersonNotes(vault, pubkey, writeRelays, { until, since, cursors, limit = PERSON_PAGE, defaults = true, maxWait = 8000, onNotes, query = streamQuery } = {}) {
  const mine = e => e?.pubkey === pubkey && NOTE_KINDS.includes(e.kind)
  // Each note is kept as it lands, and `onNotes()` told, so the list can draw before the slowest relay has answered.
  const onevent = onNotes && (ev => { if (mine(ev)) { remember(pubkey, [ev]); onNotes() } })
  const relays = uniq([...writeRelays, ...(defaults ? ownRead() : [])])
  const filter = { kinds: NOTE_KINDS, authors: [pubkey], limit }
  // Only their own notes move a relay's point: a relay that answers with someone else's says nothing about theirs.
  const evs = cursors
    ? await pageRelays(cursors, relays, filter, async (r, f) => (await query(r, f, { maxWait, onevent })).filter(mine), { since })
    : await query(relays, { ...filter, ...(until ? { until } : {}) }, { maxWait, onevent })
  const theirs = evs.filter(mine)
  remember(pubkey, theirs)
  return theirs.length
}

/** querySync that also hands each event to `onevent` as it lands (nostr-tools' querySync keeps its own). */
export const streamQuery = (relays, filter, { onevent, ...params } = {}) => onevent
  ? new Promise(resolve => {
    const evs = []
    pool.subscribeEose(relays, filter, { ...params, onevent(ev) { evs.push(ev); onevent(ev) }, onclose() { resolve(evs) } })
  })
  : pool.querySync(relays, filter, params)

/** Calls `fn` at most once every `ms`, the first at once and the last never dropped. -> the throttled function */
export function throttled(fn, ms) {
  let at = 0, timer = null
  return () => {
    if (timer) return
    const wait = Math.max(0, at + ms - Date.now())
    timer = setTimeout(() => { timer = null; at = Date.now(); fn() }, wait)
  }
}

/** A profile's opening notes: Haven's first, then your read relays and the write relays the relay directory already
 *  holds for them at once (shown as they come), then the rest of their write relays once their relay list has answered. The load counts as done only when all of those have replied, and
 *  if it still found nothing it asks everything once more with a longer wait (one 8 s try lost a stranger's notes to
 *  a busy relay). Their list may name no write relays (no 10002): then the defaults (primal, snort and the rest) are
 *  their whole set. nos.lol is not added: the pool refuses it (DEAD_RELAY_HOSTS). Notes are shown as each relay's
 *  land (at most every DRAW_MS), not once all of them have answered (profile-load audit 2026-12-07 #2).
 *  -> their notes, newest first */
/** How often the opening list is read again from what has landed while relays answer. */
export const PERSON_DRAW_MS = 150
export async function openPersonNotes(vault, pubkey, listsP, { show = () => {}, limit = PERSON_PAGE, cursors, sync = syncPersonNotes, read = readPersonNotes, drawMs = PERSON_DRAW_MS } = {}) {
  const onNotes = throttled(async () => show(await read(vault, pubkey, { limit })), drawMs)
  const held = relayDirectory.peek(pubkey)
  const heldWrite = held?.status === "list" ? held.write ?? [] : []
  const early = sync(vault, pubkey, heldWrite, { onNotes, cursors }).catch(() => 0).then(async () => show(await read(vault, pubkey, { limit })))
  const l = await listsP
  const asked = new Set([...ownRead(), ...heldWrite].map(u => String(u).replace(/\/+$/, "").toLowerCase()))
  const theirs = l.relays.write.filter(u => !asked.has(String(u).replace(/\/+$/, "").toLowerCase()))
  await Promise.all([early, theirs.length && sync(vault, pubkey, theirs, { defaults: false, onNotes, cursors }).catch(() => 0)])
  let got = await read(vault, pubkey, { limit })
  if (!got.length) {
    cursors?.clear()
    await sync(vault, pubkey, l.relays.write, { maxWait: 12000, cursors }).catch(() => 0)
    got = await read(vault, pubkey, { limit })
  }
  if (!cursors) return got
  // Notes kept from before (Haven, an earlier visit) that sit below what the relays sent: the relays are paged down
  // to them, so the list reaches them with no days missing in between (net/person-pages.js).
  await fillGap(cursors, async until => (await read(vault, pubkey, { until, limit: 1 }))[0],
    (relays, since) => sync(vault, pubkey, relays, { defaults: false, since, cursors }).catch(() => 0))
  return clip(await read(vault, pubkey, { limit }), cursors)
}

/** A page further back for a profile opened with `cursors`: every relay that still has more is asked from its own
 *  point (not from the oldest note of the merged list), then what is held at or before `until` (the list's last note)
 *  is read, down to the new frontier. Haven isn't asked first: what it holds may sit below a gap. -> the page */
export async function olderPersonNotes(vault, pubkey, cursors, until, { online = true, limit = PERSON_PAGE, sync = syncPersonNotes, read = readPersonNotes } = {}) {
  if (online) await sync(vault, pubkey, liveRelays(cursors), { defaults: false, cursors }).catch(() => 0)
  return clip(await read(vault, pubkey, { until, limit }), cursors)
}

const articles = new Map() // pubkey -> [kind 30023], for the same profiles as `fetched`
/** Their articles (kind 30023) from their write relays and your read relays, kept in memory like their notes. -> [event] */
export async function fetchPersonArticles(pubkey, writeRelays, { limit = 50, query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  if (articles.has(pubkey)) return articles.get(pubkey)
  const evs = await query(uniq([...writeRelays, ...ownRead()]), { kinds: [30023], authors: [pubkey], limit }, { maxWait: 8000 })
  const theirs = evs.filter(e => e.pubkey === pubkey && e.kind === 30023)
  articles.set(pubkey, theirs)
  while (articles.size > KEEP_PROFILES) articles.delete(articles.keys().next().value)
  return theirs
}

const tagged = new Map() // pubkey -> Map(id -> event): notes by others that tag them, for the same profiles as `fetched`
// pubkey -> when (unix s, this device's clock) the last opening ask for their tagged notes started. `since` comes
// from here, never from the notes kept: those are strangers' notes, and one dated in the year 2100 would hold every
// later ask past any real mention (#2705 review).
const taggedAskedAt = new Map()
/** A `since` asked a little before the newest note held: a relay may have stored a note dated just before it late. */
export const SINCE_SLACK_S = 60
/** After an ask: is at least one of `relays` connected? With none (dead sockets on coming back to the front, mobile
 *  Safari), the ask heard nothing, so its time must not become the next `since` (#2705 review follow-up). */
export function anyConnected(relays, status = pool.listConnectionStatus()) {
  return relays.some(u => { try { return status.get(normalizeURL(u)) === true } catch { return false } })
}
/** Their notes that arrived live (profile-live.js), kept with the ones this page fetched. */
export const keepPersonNotes = (pubkey, evs) => remember(pubkey, evs.filter(e => e?.pubkey === pubkey && NOTE_KINDS.includes(e.kind)))
/** One page of notes by others that tag them (ProfileFeedLoader's tagged filter, kind 1 here) at or before `until`,
 *  from `relays` (their read relays: NIP-65 sends mentions there) and the index relays, kept in memory.
 *  -> what is kept for them at or before `until`, newest first */
export async function fetchTagged(pubkey, relays, { until, newerOnly = false, limit = PERSON_PAGE, query = (r, f, o) => pool.querySync(r, f, o), connected = anyConnected } = {}) {
  // `newerOnly` (the opening list, asked again): with an opening ask already made for them, only what came after it.
  const opening = !until, startedAt = Math.floor(Date.now() / 1000)
  const askedAt = newerOnly && opening && tagged.has(pubkey) ? taggedAskedAt.get(pubkey) : undefined
  const urls = uniq([...relays, ...ownRead()])
  const evs = await query(urls, { kinds: [1], "#p": [pubkey], limit, ...(until ? { until } : {}), ...(askedAt ? { since: askedAt - SINCE_SLACK_S } : {}) }, { maxWait: 8000 })
  if (opening && connected(urls)) taggedAskedAt.set(pubkey, startedAt)
  const page = evs.filter(e => e.kind === 1 && e.pubkey !== pubkey && e.tags.some(t => t[0] === "p" && t[1] === pubkey))
  const have = tagged.get(pubkey) ?? new Map()
  tagged.delete(pubkey)
  tagged.set(pubkey, have)
  for (const ev of page) have.set(ev.id, ev)
  while (tagged.size > KEEP_PROFILES) { const gone = tagged.keys().next().value; tagged.delete(gone); taggedAskedAt.delete(gone) }
  return [...have.values()].filter(e => !until || e.created_at <= until).sort((a, b) => b.created_at - a.created_at)
}

/** Your own profile, one page further back than it shows (at or before `until`): the network's page goes into Haven's
 *  outbox, as syncOwn's opening 300 do, then the outbox is read. Offline, the outbox alone. Your notes and reposts are
 *  already signed; nothing here signs. -> the page, newest first */
export async function ownOlder(vault, pubkey, relays, until, { online = true, limit = PERSON_PAGE, query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  if (online) await syncOwnPage(vault, pubkey, relays, { until, limit, query }).catch(() => 0)
  const evs = await vault.outbox.query({ kinds: NOTE_KINDS, authors: [pubkey], until, limit })
  return evs.sort((a, b) => b.created_at - a.created_at)
}

/** Your own notes and reposts from the network into Haven's outbox (`kinds`: one of them). syncOwn fetches no
 *  reposts, so the opening load asks for them here, as deep as its 300 notes. -> how many were stored */
export async function syncOwnPage(vault, pubkey, relays, { until, since, limit = PERSON_PAGE, kinds = NOTE_KINDS, query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const evs = await query(uniq(relays), { kinds, authors: [pubkey], limit, ...(until ? { until } : {}), ...(since ? { since } : {}) }, { maxWait: 8000 })
  let stored = 0
  for (const ev of evs) if (ev.pubkey === pubkey && kinds.includes(ev.kind) && (await vault.outbox.event(ev)).ok) stored++
  return stored
}

/** Their page on Brainstorm, the web's trust explorer (NostrWebLink.swift profile link). */
export const brainstormLink = pubkey => `https://brainstorm.world/p/${nprofileEncode({ pubkey })}`
