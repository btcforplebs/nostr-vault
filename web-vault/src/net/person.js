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
import { PAGE_WAIT_MS, askPage, olderPages, openPages, pageRelays, relayCursors, wholeMark } from "./person-pages.js"
import { loadSession } from "../session.js"
import { storeAll } from "./sync.js"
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
// Where each relay is in a profile's list (net/person-pages.js), for as long as the notes it stands for are kept: a
// profile opened again in this page load goes on from there. One each for their notes, the ones that tag them, yours.
const books = { notes: new Map(), tagged: new Map(), own: new Map() }
function bookOf(kind, pubkey) {
  const all = books[kind], book = all.get(pubkey) ?? relayCursors()
  all.delete(pubkey)
  all.set(pubkey, book)
  while (all.size > KEEP_PROFILES * 5) all.delete(all.keys().next().value)
  return book
}
export const personBook = pubkey => bookOf("notes", pubkey)
export const taggedBook = pubkey => bookOf("tagged", pubkey)
export const ownBook = pubkey => bookOf("own", pubkey)
// How far down each profile's list had no gap when it was last on screen, for the signed-in account:
// { pubkey: wholeMark }, the profiles opened last at the end. After a reload that part shows at once again, also offline
// or while a relay doesn't answer. Named "<name>:<pubkey>", so sign-out takes it (haven/vault.js accountKeys).
const WHOLE_KEEP = 50 // as many profiles as the people store has
const wholeKey = () => { const me = globalThis.localStorage && loadSession(localStorage)?.pubkey; return me ? `nv-profile-whole:${me}` : null }
const readWhole = k => { try { return JSON.parse(localStorage.getItem(k)) ?? {} } catch { return {} } }
/** The book goes on from the part kept for this profile, and keeps it from here on. `ids`: see wholeMark. `sure()`:
 *  whether these are the relays of the person's own list: a list from stand-ins never replaces one from those. */
function keepWhole(book, pubkey, { ids, sure = () => true } = {}) {
  const k = wholeKey()
  if (k && !book.size && !book.trusted.size) book.kept = readWhole(k)[pubkey] ?? null
  book.recall = () => { const mark = k && readWhole(k)[pubkey]; return mark?.sure ? mark : null }
  book.keep = list => {
    if (!k || wholeKey() !== k) return // signed out, or another account, meanwhile
    const { [pubkey]: had, ...rest } = readWhole(k), mark = { ...wholeMark(list, { ids }), ...(sure() ? { sure: true } : {}) }
    if (had?.sure && !mark.sure) return
    try { localStorage.setItem(k, JSON.stringify(Object.fromEntries([...Object.entries(rest).slice(1 - WHOLE_KEEP), [pubkey, mark]]))) } catch {}
  }
}
/** Haven answers at most 1,000 to one ask (a higher limit gets 250), so more is read this many at a time. */
const HAVEN_PAGE = 500
/** The newest `limit` events of `filter` in a Haven route, all of them when there are fewer. */
async function readHaven(route, filter, limit) {
  const got = new Map(), n = Math.min(HAVEN_PAGE, limit)
  let until = filter.until
  while (got.size < limit) {
    const evs = await route.query({ ...filter, limit: n, ...(until != null ? { until } : {}) }), had = got.size
    for (const ev of evs) got.set(ev.id, ev)
    if (evs.length < n || evs.some(e => until != null && e.created_at > until)) break
    const oldest = Math.min(...evs.map(e => e.created_at))
    until = got.size > had ? oldest : oldest - 1
  }
  return [...got.values()]
}
const byTime = (a, b) => b.created_at - a.created_at
/** One relay's answer as pageRelays takes it; `query` (tests) may give a plain list. */
const askOne = ([url], filter, params) => askPage(url, filter, params)
const answerOf = r => (Array.isArray(r) ? { events: r, ended: "answered" } : r)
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
  while (fetched.size > KEEP_PROFILES) { const gone = fetched.keys().next().value; fetched.delete(gone); books.notes.delete(gone) }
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
export const forgetLists = () => { keptLists.clear(); hydrated.clear(); fetched.clear(); tagged.clear(); for (const b of Object.values(books)) b.clear(); for (const t of writes.values()) clearTimeout(t); writes.clear() }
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

/** Offline: the lists held for them, from this page load or an earlier one; with none, the defaults stand in. */
export const offlinePersonLists = async pubkey => keptLists.get(pubkey) ?? await keptBefore(pubkey) ?? { relays: { read: DEFAULT_RELAYS, write: DEFAULT_RELAYS }, contacts: undefined }

/** Whether two lists name the same relays, in any order. */
export const sameRelays = (a, b) => ["read", "write"].every(k => {
  const [x, y] = [a, b].map(l => (l?.relays?.[k] ?? []).map(bare).sort().join())
  return x === y
})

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
  const saved = await readHaven(vault.feed, { kinds: NOTE_KINDS, authors: [pubkey], ...(until ? { until } : {}) }, limit)
  const byId = new Map()
  for (const ev of [...saved, ...(fetched.get(pubkey)?.values() ?? [])])
    if (ev.pubkey === pubkey && NOTE_KINDS.includes(ev.kind) && (!until || ev.created_at <= until)) byId.set(ev.id, ev)
  return [...byId.values()].sort((a, b) => b.created_at - a.created_at).slice(0, limit)
}

/** One page of their notes and reposts (at or before `until`, if set) from their write relays and, unless `defaults`
 *  is false, your read relays, kept in memory. With `cursors` (net/person-pages.js) each relay is asked on its own,
 *  at or before its own point (`until` is not used; `since`: no further back), and its point moved on.
 *  -> how many the network had */
export async function syncPersonNotes(vault, pubkey, writeRelays, { until, since, witness, cursors, limit = PERSON_PAGE, defaults = true, maxWait = PAGE_WAIT_MS, onNotes, query = cursors ? askOne : streamQuery } = {}) {
  const mine = e => e?.pubkey === pubkey && NOTE_KINDS.includes(e.kind)
  // Each note is kept as it lands, and `onNotes()` told, so the list can draw before the slowest relay has answered.
  const onevent = onNotes && (ev => { if (mine(ev)) { remember(pubkey, [ev]); onNotes() } })
  const relays = uniq([...writeRelays, ...(defaults ? ownRead() : [])])
  const filter = { kinds: NOTE_KINDS, authors: [pubkey], limit }
  if (!cursors) {
    const theirs = (await query(relays, { ...filter, ...(until ? { until } : {}) }, { maxWait, onevent })).filter(mine)
    remember(pubkey, theirs)
    return theirs.length
  }
  // Only their own notes move a relay's point: a relay that answers with someone else's says nothing about theirs.
  // Kept before the point moves, so the list never reaches past a note it doesn't have.
  return (await pageRelays(cursors, relays, filter, async (r, f) => {
    const { events, ended } = answerOf(await query(r, f, { maxWait, onevent })), theirs = events.filter(mine)
    remember(pubkey, theirs)
    return { events: theirs, ended }
  }, { since, witness })).length
}

/** querySync that also hands each event to `onevent` as it lands (nostr-tools' querySync keeps its own). */
export const streamQuery = (relays, filter, { onevent, ...params } = {}) => onevent
  ? new Promise(resolve => {
    const evs = []
    pool.subscribeEose(relays, filter, { ...params, onevent(ev) { evs.push(ev); onevent(ev) }, onclose() { resolve(evs) } })
  })
  : pool.querySync(relays, filter, params)

export { throttled } from "./person-pages.js"

/** How often the opening list is read again from what has landed while relays answer. */
export const PERSON_DRAW_MS = 150
const bare = u => String(u).replace(/\/+$/, "").toLowerCase()
/** A profile's opening notes: Haven's first, then your read relays and the write relays the relay directory already
 *  holds for them at once (shown as they come), then the rest of their write relays once their relay list has
 *  answered. Their list may name no write relays (no 10002): then the defaults (primal, snort and the rest) are
 *  their whole set. nos.lol is not added: the pool refuses it (DEAD_RELAY_HOSTS). Notes are shown as each relay's
 *  land (at most every PERSON_DRAW_MS), not once all of them have answered (profile-load audit 2026-12-07 #2), and
 *  only as far down as no day can be missing (net/person-pages.js). If they all answered with nothing, they are
 *  asked once more with a longer wait. -> their notes, newest first */
export async function openPersonNotes(vault, pubkey, listsP, { show, limit = PERSON_PAGE, cursors = relayCursors(), sync = syncPersonNotes, read = readPersonNotes, drawMs = PERSON_DRAW_MS } = {}) {
  const held = relayDirectory.peek(pubkey)
  const first = uniq([...(held?.status === "list" ? held.write ?? [] : []), ...ownRead()]), asked = new Set(first.map(bare))
  let write = [], found = false
  keepWhole(cursors, pubkey, { ids: true, sure: () => found }) // the people store holds only the newest notes
  return openPages(cursors, {
    first, limit, show, drawMs,
    rest: listsP.then(l => (found = !!l.found, write = l.relays.write).filter(u => !asked.has(bare(u)))),
    page: (relays, o) => sync(vault, pubkey, relays, { defaults: false, cursors, ...o }),
    read: (n, until) => read(vault, pubkey, { limit: n, until }),
    retry: () => sync(vault, pubkey, write, { maxWait: 12000, cursors }),
  })
}

/** A page further back for a profile opened with `cursors`: every relay that still has more is asked from its own
 *  point (not from the oldest note of the merged list). -> their notes from the top down to the new end */
export const olderPersonNotes = (vault, pubkey, cursors, { limit = PERSON_PAGE, sync = syncPersonNotes, read = readPersonNotes } = {}) =>
  olderPages(cursors, {
    limit,
    page: (relays, o) => sync(vault, pubkey, relays, { defaults: false, cursors, ...o }),
    read: (n, until) => read(vault, pubkey, { limit: n, until }),
  })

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
/** A `since` asked a little before the newest note held: a relay may have stored a note dated just before it late. */
export const SINCE_SLACK_S = 60
/** After an ask: is at least one of `relays` connected? With none (dead sockets on coming back to the front, mobile
 *  Safari), the ask heard nothing, so its time must not become the next `since` (#2705 review follow-up). */
export function anyConnected(relays, status = pool.listConnectionStatus()) {
  return relays.some(u => { try { return status.get(normalizeURL(u)) === true } catch { return false } })
}
/** Their notes that arrived live (profile-live.js), kept with the ones this page fetched. */
export const keepPersonNotes = (pubkey, evs) => remember(pubkey, evs.filter(e => e?.pubkey === pubkey && NOTE_KINDS.includes(e.kind)))
/** Notes by others that tag them (ProfileFeedLoader's tagged filter, kind 1 here), kept in memory. Their own notes that
 *  tag themselves aren't shown but take places in a relay's page, so they count in how far down it was read. */
const taggedPages = (pubkey, book, query, limit) => ({
  limit,
  read: async (n, until) => [...(tagged.get(pubkey)?.values() ?? [])].filter(e => until == null || e.created_at <= until).sort(byTime).slice(0, n),
  page: (relays, { onNotes, ...o }) => pageRelays(book, relays, { kinds: [1], "#p": [pubkey], limit }, async (r, f) => {
    const { events, ended } = answerOf(await query(r, f, { maxWait: PAGE_WAIT_MS }))
    const page = events.filter(e => e.kind === 1 && e.tags.some(t => t[0] === "p" && t[1] === pubkey))
    const have = tagged.get(pubkey) ?? new Map()
    tagged.delete(pubkey)
    tagged.set(pubkey, have)
    for (const ev of page) if (ev.pubkey !== pubkey) have.set(ev.id, ev)
    while (tagged.size > KEEP_PROFILES) { const gone = tagged.keys().next().value; tagged.delete(gone); books.tagged.delete(gone) }
    if (page.length) onNotes?.()
    return { events: page, ended }
  }, o),
})
/** The Tagged tab's opening list, from `relays` (their read relays: NIP-65 sends mentions there) and your read relays.
 *  Opened again in this page load, each relay is asked only for what came since. -> [event], newest first */
export const openTagged = (pubkey, relays, { show, book = taggedBook(pubkey), limit = PERSON_PAGE, query = askOne } = {}) =>
  openPages(book, { ...taggedPages(pubkey, book, query, limit), first: uniq([...relays, ...ownRead()]), show })
/** A page further back of what openTagged opened. -> the whole list */
export const olderTagged = (pubkey, { book = taggedBook(pubkey), limit = PERSON_PAGE, query = askOne } = {}) =>
  olderPages(book, taggedPages(pubkey, book, query, limit))

/** Haven's answer to a write. "error:" is its store failing (full, say), so the page throws and is asked again; any
 *  other no (a duplicate, a note you deleted) is final and must not hold the list. */
const saved = r => { if (!r?.ok && /^error:/.test(r?.message ?? "")) throw new Error(r.message); return r }
/** Your notes and reposts from your write relays into Haven's outbox, and read from there. They are already signed;
 *  nothing here signs. A page Haven couldn't save counts as missed. */
const ownPages = (vault, pubkey, book, query, limit) => ({
  limit,
  read: async (n, until) => (await readHaven(vault.outbox, { kinds: NOTE_KINDS, authors: [pubkey], ...(until != null ? { until } : {}) }, n)).sort(byTime).slice(0, n),
  page: (relays, { onNotes, ...o }) => pageRelays(book, relays, { kinds: NOTE_KINDS, authors: [pubkey], limit }, async (r, f) => {
    const { events, ended } = answerOf(await query(r, f, { maxWait: PAGE_WAIT_MS }))
    const mine = events.filter(e => e.pubkey === pubkey && NOTE_KINDS.includes(e.kind))
    if (mine.length) { await storeAll({ event: ev => vault.outbox.event(ev).then(saved) }, mine); onNotes?.() }
    return { events: mine, ended }
  }, o),
})
/** Your own profile's opening list. `sure`: `relays` has your own relay list, not only the stand-ins. The outbox may hold notes from long ago (an import, a post made here), so it shows
 *  only as far down as your relays have been read. -> [event], newest first */
export async function openOwnNotes(vault, pubkey, relays, { show, book = ownBook(pubkey), limit = 300, sure = true, query = askOne } = {}) {
  const o = ownPages(vault, pubkey, book, query, limit)
  const known = { sure: () => sure }
  if ((await o.read(1)).length) keepWhole(book, pubkey, known)
  else { book.forget(); keepWhole(book, pubkey, known); book.kept = null } // the outbox was emptied: what was read before is gone
  return openPages(book, { ...o, first: uniq(relays), show })
}
/** Your own profile, one page further back. -> the whole list */
export const ownOlder = (vault, pubkey, { book = ownBook(pubkey), limit = PERSON_PAGE, query = askOne } = {}) =>
  olderPages(book, ownPages(vault, pubkey, book, query, limit))

/** Your own events of `kinds` from the network into Haven's outbox (your profile's articles). -> how many were stored */
export async function syncOwnPage(vault, pubkey, relays, { until, since, limit = PERSON_PAGE, kinds = NOTE_KINDS, query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const evs = await query(uniq(relays), { kinds, authors: [pubkey], limit, ...(until ? { until } : {}), ...(since ? { since } : {}) }, { maxWait: 8000 })
  let stored = 0
  for (const ev of evs) if (ev.pubkey === pubkey && kinds.includes(ev.kind) && (await vault.outbox.event(ev)).ok) stored++
  return stored
}

/** Their page on Brainstorm, the web's trust explorer (NostrWebLink.swift profile link). */
export const brainstormLink = pubkey => `https://brainstorm.world/p/${nprofileEncode({ pubkey })}`
