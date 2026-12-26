// People the user blocked: their kind 10000 mute list (NIP-51), the same list the iPhone app writes when you block
// someone there. A block hides, it never deletes: the screens filter what they draw, nothing stored is removed.
// The list is kept in Haven's outbox (the user's own events live there), so it holds offline. Blocking and
// unblocking (setBlock) publish a new list built on the newest one found, the way follows.js edits the follow list.
//
// Public entries are the tags. A private part, when there is one, is the content: a JSON array of tags encrypted
// to the user's own key (NIP-44, or NIP-04 from older clients). Only a signer that can decrypt reads it; when this
// one can't, `privateNote` says why and only the public part applies. People are the `p` entries; muted words
// (`word`), hashtags (`t`) and threads (`e`) ride on the same Set as `words`, `hashtags` and `threads` (muteSet), so
// every screen that already hides blocked people's notes hides muted ones too.
import { paced } from "./low-data.js"
import { verifyEvent } from "nostr-tools/pure"
import { pool, publishRelays, relayLists, BROADCAST_RELAYS, DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "./pool.js"
import { askRelay, editKnown, MAX_SKEW } from "./follows.js"
import { checkSigned } from "./sync.js"
import { inTurn, timedCtx } from "./in-turn.js"
import { partTags, sealPart } from "./private-list-part.js"
import { hasMutedWord, isBlockedSubject, isMutedNote as gateMuted, gateWeb, noteSubject } from "./web-gate.js"
import { findExtension } from "../signer/nip07.js"
import { canDecrypt } from "../session.js"
import { groupNotifications, classify } from "./notifications.js"

const HEX64 = /^[0-9a-f]{64}$/
const newest = evs => evs.reduce((a, e) => (!a || e.created_at > a.created_at ? e : a), undefined)

/** Hex pubkeys from a list of tags: valid `p` tags only, lowercased, once each. */
export function pTags(tags) {
  return uniq((Array.isArray(tags) ? tags : []).filter(t => Array.isArray(t) && t[0] === "p" && HEX64.test(String(t[1] ?? "").toLowerCase())).map(t => t[1].toLowerCase()))
}

/** The list's muted words (lowercased), hashtags (lowercased, no #) and threads (event ids), from a list of tags. */
export function muteEntries(tags) {
  const ts = (Array.isArray(tags) ? tags : []).filter(t => Array.isArray(t) && typeof t[1] === "string" && t[1].trim())
  // Not pool.js's uniq: `state` below calls this while the modules load, when pool.js may not have run yet.
  const of = name => [...new Set(ts.filter(t => t[0] === name).map(t => t[1].trim().toLowerCase()))]
  return {
    words: of("word"),
    hashtags: new Set(of("t").map(t => t.replace(/^#/, ""))),
    threads: new Set(of("e").filter(id => HEX64.test(id))),
  }
}

/** How many entries a list of tags holds: people, muted words, hashtags and threads, each once (the size guard's count). */
export function entryCount(tags) {
  const { words, hashtags, threads } = muteEntries(tags)
  return pTags(tags).length + words.length + hashtags.size + threads.size
}

/** A Set of blocked pubkeys carrying the muted words, hashtags and threads (muteEntries) along with it. */
export function muteSet(pubkeys = [], tags = []) {
  return Object.assign(new Set(pubkeys), muteEntries(tags))
}

/** True when `blocked` hides anything: people, or muted words, hashtags or threads. */
export const blocksAny = blocked => !!blocked && (blocked.size > 0 || blocked.words?.length > 0 || blocked.hashtags?.size > 0 || blocked.threads?.size > 0)

/** True when a note's own words, hashtags or thread are muted (the gate's rule, web-gate.js). */
export const isMutedNote = (ev, blocked) => !!blocked && gateMuted(ev, blocked)

/** NIP-04 ciphertext carries "?iv="; anything else is taken as NIP-44. */
export const isNip04 = s => /\?iv=/.test(s)

/**
 * How this session can open the private part. -> { decrypt: (ciphertext) => Promise<string> } or { reason }.
 * The signer opens it: a bunker through its nip44_decrypt / nip04_decrypt (signer/nip46.js bunkerCrypto), an
 * extension if it offers the matching scheme. `ext` is for tests.
 */
export async function decrypterFor(session, { ext, signer } = {}) {
  if (!canDecrypt(session)) return { reason: "this sign-in can't decrypt" }
  if (!ext && signer?.crypto) {
    const c = signer.crypto
    return { decrypt: ct => (isNip04(ct) ? c.decrypt04(session.pubkey, ct) : c.decrypt(session.pubkey, ct)) }
  }
  if (session.method === "nip46") return { reason: "your bunker isn't connected" }
  if (session.method === "app") return { reason: "the app isn't answering" }
  if (session.method === "local") return { reason: "your key isn't unlocked" }
  const nostr = ext ?? (await findExtension())
  if (!nostr) return { reason: "your Nostr extension isn't there" }
  return {
    decrypt: async c => {
      const scheme = isNip04(c) ? "nip04" : "nip44"
      if (typeof nostr[scheme]?.decrypt !== "function") throw new Error(`your extension doesn't offer ${scheme.toUpperCase()} decryption`)
      return nostr[scheme].decrypt(session.pubkey, c)
    },
  }
}

/** The private entries of a kind 10000. -> { pubkeys, tags, note } where note is "" when nothing was left unread. */
export async function privateBlocks(ev, opener) {
  const c = typeof ev?.content === "string" ? ev.content.trim() : ""
  if (!c) return { pubkeys: [], tags: [], note: "" }
  if (!opener?.decrypt) return { pubkeys: [], tags: [], note: opener?.reason ?? "no way to decrypt" }
  try {
    const tags = partTags(await opener.decrypt(c)) // a signer can answer with anything: only a list of tags counts
    if (!tags) throw new Error("it isn't a list")
    return { pubkeys: pTags(tags), tags, note: "" }
  } catch (e) {
    return { pubkeys: [], tags: [], note: e?.message ? String(e.message) : "couldn't decrypt it" }
  }
}

/** The newest kind 10000 Haven's outbox holds for the user. Works offline. */
export async function readBlockList(vault, pubkey) {
  return newest(await vault.outbox.query({ kinds: [10000], authors: [pubkey] }))
}

/** Fetch the newest kind 10000 from the network into Haven's outbox, then read it back. `query` is for tests. */
export async function refreshBlockList(vault, pubkey, relays, { query = (r, f, o) => pool.querySync(r, f, o), log = () => {} } = {}) {
  const ev = newest((await query(uniq(relays), { kinds: [10000], authors: [pubkey] }, { maxWait: 6000 })).filter(e => e?.kind === 10000 && e.pubkey === pubkey))
  if (ev) {
    const r = await vault.outbox.event(ev)
    if (!r.ok && !/^duplicate:/.test(r.message)) log("blocks-store-refused", { message: r.message })
  }
  return readBlockList(vault, pubkey)
}

// What the screens read. One list per signed-in account; a new account starts empty.
const empty = pubkey => ({ pubkey, blocked: muteSet(), publicBlocked: new Set(), privateBlocked: new Set(), privateTags: [], publicWords: [], privateWords: [], privateNote: "", privateKept: false, privatePending: false, eventId: null, publicEntries: 0 })
let state = empty(null)
let loading = null
let asked = new Set() // relays already asked for this account's list
let checkedAt = 0 // when the relays were last asked for this account's list (recheckBlocks)
let last = null // the last loadBlocks call's { ctx, relays, opts }, for the check when the tab comes back
const listeners = new Set()

export const getBlocks = () => state
/** Forget the loaded list, so the next loadBlocks reads it again (tests; a new account resets on its own). */
export function resetBlocks() { state = empty(null); loading = null; asked = new Set(); checkedAt = 0; last = null; for (const cb of listeners) cb() }
export function onBlocks(cb) { listeners.add(cb); return () => listeners.delete(cb) }
/** Stop asking for the list when the tab comes back (sign-out: the vault is being wiped and the bunker revoked). The
 *  list on screen stays until the page reloads. */
export function stopBlocks() { last = null; checkedAt = Infinity }

// The same list is read again only when its private part couldn't be opened last time (a bunker that hadn't
// connected yet, an extension that was locked): this try may open it. The public part applies at once, before the
// private part is opened (a bunker can take up to 90 s to answer): until it opens, the private entries already in
// force stay, so nothing muted privately shows in between (muted-words check 12-07 §3E).
async function apply(pubkey, ev, opener) {
  // Another account's list, read before a switch (or sign-out) and landing after it: never shown.
  if (state.pubkey !== pubkey) return
  if (!ev || (ev.id === state.eventId && !state.privateNote)) return
  if (superseded(ev)) return // never go back to an older list
  const hasPrivate = typeof ev.content === "string" && !!ev.content.trim()
  // The private entries in force now (this account's), kept while the new private part is opened and if it won't open.
  const keep = hasPrivate && state.pubkey === pubkey ? { pubkeys: [...state.privateBlocked], tags: state.privateTags ?? [] } : null
  if (hasPrivate && opener?.decrypt) show(pubkey, ev, { ...(keep ?? { pubkeys: [], tags: [] }), note: "" }, true)
  let priv = await privateBlocks(ev, opener)
  if (state.pubkey !== pubkey) return // signed out or switched while decrypting
  if (superseded(ev)) return // a newer list landed meanwhile
  // It didn't open (a bunker that timed out): the private entries already in force stay, with the note saying why, so
  // nothing muted privately shows again. A private part with nothing kept stays empty, as before.
  if (priv.note && keep && (keep.pubkeys.length || keep.tags.length)) priv = { ...keep, note: priv.note, kept: true }
  show(pubkey, ev, priv, false)
}

// True when `ev` isn't the list in force and loses to it: older, or the same second with the higher id
// (newestBlockList's tie rule), so two lists signed in one second land the same way whichever order they arrive in.
const superseded = ev => !!state.eventId && ev.id !== state.eventId &&
  (ev.created_at < (state.created_at ?? 0) || (ev.created_at === state.created_at && ev.id > state.eventId))

function show(pubkey, ev, priv, pending) {
  state = { pubkey, blocked: muteSet([...pTags(ev.tags), ...priv.pubkeys], [...(ev.tags ?? []), ...priv.tags]), publicBlocked: new Set(pTags(ev.tags)), privateBlocked: new Set(priv.pubkeys), privateTags: priv.tags, publicWords: muteEntries(ev.tags).words, privateWords: muteEntries(priv.tags).words, privateNote: priv.note, privateKept: !!priv.kept, privatePending: pending, eventId: ev.id, created_at: ev.created_at, publicEntries: entryCount(ev.tags) }
  for (const cb of listeners) cb()
}

/** A line for the Private sections (Blocked, Muted Words) while the entries shown aren't the newest list's own: its
 *  private part is still being opened, or didn't open and the earlier entries stayed. "" otherwise. */
export function privateStatus({ privatePending, privateKept, privateNote } = {}) {
  if (privatePending) return "Opening the private part of your newest list. These are the entries from before it."
  if (privateKept) return `The private part of your newest list couldn't be opened (${privateNote}). These are the entries from before it.`
  return ""
}

/**
 * Load the block list for an account: Haven's copy first (so offline works), then the network's if it is newer.
 * A later call for the same account asks only relays not asked yet (the account's own relays arrive after sign-in,
 * once its kind 10002 is read), and tries the private part again if it couldn't be opened. `opener` and `query`
 * are for tests.
 */
export function loadBlocks({ vault, session, signer }, relays, { opener, query, log } = {}) {
  const pubkey = session.pubkey
  const fresh = uniq(relays).filter(r => !asked.has(r))
  if (state.pubkey === pubkey && loading && !fresh.length) return loading
  if (state.pubkey !== pubkey) { state = empty(pubkey); asked = new Set(); checkedAt = 0; loading = null; for (const cb of listeners) cb() }
  for (const r of fresh) asked.add(r)
  last = { ctx: { vault, session, signer }, relays, opts: { opener, query, log } }
  watchReturn()
  if (fresh.length) checkedAt = Date.now()
  const before = loading ?? Promise.resolve() // one load at a time per account, so lists land in order
  loading = before.then(async () => {
    const open = opener ?? (await decrypterFor(session, { signer }))
    await apply(pubkey, await readBlockList(vault, pubkey), open)
    if (globalThis.navigator?.onLine === false || !fresh.length) return
    await apply(pubkey, await refreshBlockList(vault, pubkey, fresh, { query, log }), open)
  }).catch(e => log?.("blocks-load-failed", { message: String(e?.message ?? e) }))
  return loading
}

/** How often coming back to the tab asks the relays for the list again, at most. */
export const RECHECK_MS = 3 * 60_000
/** In Low data, at most every 15 minutes (net/low-data.js). */
export const RECHECK_LOW_MS = 15 * 60_000

/**
 * Ask every relay for the account's list again, when the tab comes back into view: a word muted on another device
 * otherwise only arrived on the next page load (muted-words check 12-07 §3D). At most once per RECHECK_MS, offline
 * never, and only for the account already loaded. In line with loadBlocks, so lists land in order. `now` is for
 * tests. -> the load's promise, or null when nothing was asked.
 */
export function recheckBlocks({ vault, session, signer }, relays, { opener, query, log, now = Date.now } = {}) {
  const pubkey = session?.pubkey
  if (!pubkey || state.pubkey !== pubkey || globalThis.navigator?.onLine === false) return null
  if (now() - checkedAt < paced(RECHECK_MS, RECHECK_LOW_MS)) return null
  checkedAt = now()
  const before = loading ?? Promise.resolve()
  loading = before.then(async () => {
    const open = opener ?? (await decrypterFor(session, { signer }))
    await apply(pubkey, await refreshBlockList(vault, pubkey, uniq(relays), { query, log }), open)
  }).catch(e => log?.("blocks-recheck-failed", { message: String(e?.message ?? e) }))
  return loading
}

// One listener per page: the tab coming back (visibilitychange to visible) rechecks the last loaded account's list.
let watching = false
function watchReturn() {
  const doc = globalThis.document
  if (watching || !doc?.addEventListener) return
  watching = true
  doc.addEventListener("visibilitychange", () => {
    if (doc.visibilityState === "visible" && last) recheckBlocks(last.ctx, last.relays, last.opts)
  })
}

/** Show a block list this page just signed (Recover a List's merge), as setBlock does after its own. */
export async function showBlockList(ctx, ev) {
  if (state.pubkey === ctx.session.pubkey) await apply(ctx.session.pubkey, ev, await decrypterFor(ctx.session, { signer: ctx.signer }))
}

/** True when a note is a blocked person's, a repost of one (someone you follow can repost a blocked person), or a reply
 *  to one, when `authorOf` knows who wrote the parent (the iPhone's FeedFilterEngine.isBlocked). A repost whose note
 *  doesn't check is hidden if its p tag names a blocked person, but a p tag never clears one: the card checks the note
 *  it fetches by id instead (repostState). Step 1 of the one gate (web-gate.js isBlockedSubject), so this and the gate
 *  can't disagree. */
export function isBlockedNote(ev, blocked, authorOf = () => null) {
  if (!ev || !blocksAny(blocked)) return false
  return isBlockedSubject(noteSubject(ev, { authorOf }), blockWeb(blocked))
}
// The block list as the gate reads it, built once per list (the screens filter hundreds of notes against one list).
const blockWebs = new WeakMap()
function blockWeb(blocked) {
  if (!blockWebs.has(blocked)) blockWebs.set(blocked, gateWeb({ blocked }))
  return blockWebs.get(blocked)
}

/** Why a note pulled in around another (a thread's root, a reply's parent, a quote) is hidden, or null: "blocked" for
 *  a blocked person's note (or a repost of one), "word", "hashtag" or "thread" for one the mute list hides. The feed's
 *  own filter never sees these notes, since they are fetched for the card, not listed (muted-words check 12-07 §3A). */
export function hiddenWhy(ev, blocked) {
  if (!ev || !blocksAny(blocked) || !isBlockedNote(ev, blocked)) return null
  if (blocked.size && isBlockedNote(ev, peopleOnly(blocked))) return "blocked" // never offered back with Show
  const { muted, refs } = noteSubject(ev)
  if (muted.some(n => hasMutedWord(n.content, blocked.words))) return "word"
  if (muted.some(n => gateMuted(n, { hashtags: blocked.hashtags }))) return "hashtag"
  if (muted.some(n => gateMuted(n, { threads: blocked.threads })) || refs.some(id => blocked.threads?.has(String(id ?? "").toLowerCase()))) return "thread"
  return "blocked"
}
const peoples = new WeakMap()
const peopleOnly = blocked => { if (!peoples.has(blocked)) peoples.set(blocked, new Set(blocked)); return peoples.get(blocked) }

/** What a repost card shows for the note it fetched by id: "loading", "missing" (not found, or not a kind `kinds`
 *  allows), "blocked" (a blocked person's note, whoever the repost claimed it was), or "note". */
export function repostState(ev, kinds, blocked) {
  if (ev === undefined) return "loading"
  if (!kinds.has(ev?.kind)) return "missing"
  return blocksAny(blocked) && isBlockedNote(ev, blocked) ? "blocked" : "note"
}

/** Notes left once blocked people's, and replies to the blocked people's notes among them, are taken out. */
export function visibleNotes(evs, blocked) {
  if (!blocksAny(blocked)) return evs
  const byId = new Map(evs.map(ev => [ev.id, ev]))
  return evs.filter(ev => !isBlockedNote(ev, blocked, id => byId.get(id)?.pubkey))
}

/** Pubkeys left once blocked people are taken out (Search's People). */
export const visiblePeople = (pubkeys, blocked) => (blocked.size ? pubkeys.filter(pk => !blocked.has(pk.toLowerCase())) : pubkeys)

/**
 * Notification rows without blocked people: their events are dropped and the rest grouped again, so a row three
 * people liked shows two once one is blocked, and a row only blocked people made is gone.
 */
export function visibleRows(rows, blocked, pubkey) {
  if (!blocksAny(blocked)) return rows
  const evs = rows.flatMap(r => r.events).filter(ev => {
    const n = classify(ev, pubkey)
    if (!n || blocked.has(n.who)) return false
    if (n.noteId && blocked.threads?.has(n.noteId)) return false // a like or zap on a note in a muted thread
    return !((ev.kind === 1 || ev.kind === 1111) && isMutedNote(ev, blocked))
  })
  return groupNotifications(evs, pubkey)
}

/** A thread's reply tree without blocked people's replies. Their replies' own replies stay, moved up to their place. */
export function visibleReplies(replies, blocked) {
  if (!blocksAny(blocked)) return replies
  return replies.flatMap(n => {
    const children = visibleReplies(n.children, blocked)
    return isBlockedNote(n.event, blocked) ? children : [{ event: n.event, children }]
  })
}

// ---- Blocking and unblocking ----

const now = () => Math.floor(Date.now() / 1000)

/** The newest kind 10000 by `pubkey` (ties: the lower id), skipping lists dated MAX_SKEW or more ahead. */
export function newestBlockList(lists, pubkey, at = now()) {
  let best
  for (const ev of lists) {
    if (ev?.kind !== 10000 || ev.pubkey !== pubkey || ev.created_at >= at + MAX_SKEW) continue
    if (!best || ev.created_at > best.created_at || (ev.created_at === best.created_at && ev.id < best.id)) best = ev
  }
  return best
}

/**
 * The relays of the user's newest kind 10002 found on `relays`, the defaults and the index relays. The account's own
 * list may not be loaded yet (then it is the defaults), and a list another app wrote (Amethyst) can be on the relays
 * that 10002 names alone. `known`: a 10002 was found, or every relay asked answered without one, so "no 10002" is
 * real and not a relay that timed out. -> { urls, known }
 */
async function listedRelays({ pubkey, relays, ask }) {
  const filter = { kinds: [10002], authors: [pubkey] }
  const replies = await Promise.all(uniq([...relays, ...DEFAULT_RELAYS, ...PROFILE_RELAYS]).map(url => ask(url, filter).catch(() => ({ events: [], answered: false }))))
  const ev = replies.flatMap(r => r.events).filter(e => e?.kind === 10002 && e.pubkey === pubkey && verifiedCopy(e)).reduce((a, e) => (!a || e.created_at > a.created_at ? e : a), undefined)
  if (!ev) return { urls: [], known: replies.every(r => r.answered) }
  const { read, write } = relayLists(ev)
  return { urls: uniq([...read, ...write]), known: true }
}

/**
 * The newest kind 10000 from Haven's outbox and the network. The user's own relays are `relays` plus those its newest
 * kind 10002 names (listedRelays); purplepag.es and the old broadcast relays (where lists were also sent before 11-01) are asked too but
 * don't count unless that 10002 names them. `answered`: how many of the user's own relays sent their EOSE; `netFound`: one of them had a list;
 * `relaysKnown`: whether the 10002 is known (listedRelays), so the user's own relays are all of them.
 * `heard`: how many of all the relays asked sent their EOSE.
 * `ask` is for tests. -> { base, asked, answered, heard, netFound, relaysKnown }
 */
export async function findLatestBlockList({ vault, pubkey, relays, ask = askRelay }) {
  const filter = { kinds: [10000], authors: [pubkey] }
  const askAll = urls => Promise.all(urls.map(url => ask(url, filter).catch(() => ({ events: [], answered: false }))))
  const first = uniq([...relays, ...PROFILE_RELAYS, ...BROADCAST_RELAYS])
  const [local, firstReplies, listed] = await Promise.all([
    vault.outbox.query(filter).catch(() => []),
    askAll(first),
    listedRelays({ pubkey, relays, ask }),
  ])
  const more = listed.urls.filter(u => !first.includes(u))
  const urls = [...first, ...more]
  const replies = [...firstReplies, ...(await askAll(more))]
  const own = uniq([...relays, ...listed.urls]) // a 10002 relay counts even when it was in `first` already
  const mine = i => own.includes(urls[i])
  const lists = r => r.events.filter(ev => ev?.kind === 10000 && ev.pubkey === pubkey && verifiedCopy(ev))
  const answered = replies.filter((r, i) => r.answered && mine(i)).length
  const heard = replies.filter(r => r.answered).length
  const netFound = replies.some((r, i) => mine(i) && lists(r).length > 0)
  return { base: newestBlockList([...local, ...replies.flatMap(lists)], pubkey), asked: own.length, answered, heard, netFound, relaysKnown: listed.known }
}

/** verifyEvent on a fresh copy: it trusts a "verified" flag an event object carries (follows.js does the same). */
const verifiedCopy = ({ id, pubkey, created_at, kind, tags, content, sig }) => {
  try { return verifyEvent({ id, pubkey, created_at, kind, tags, content, sig }) } catch { return false }
}

/**
 * Why a new list may not be built, or "". A kind 10000 replaces the whole list, so one built on an old copy, or on
 * none, would drop what other apps added (Amethyst's blocks, words, hashtags, threads, the private part) and bring
 * back people unblocked elsewhere. So a new list is built on a found one only once more than half of the user's relays
 * and at least two relays in all answered (follows.js ownMajority; Logen 2026-11-02 13:21Z), and the newest copy among
 * them is the base: one relay alone may send an old copy while a slower one holds a newer list. With none found, every
 * one of the user's relays must have answered (allOwnAnswered); then none really means none yet, so the first block may
 * start one. And as follows.js's size
 * rule: when the app's list already holds more than 10 public entries (people, words, hashtags and threads; a list of
 * muted words is wiped as easily as one of people), a newest list holding fewer than half of them is a truncated or
 * stale copy, not something to build on. All of this needs the
 * user's relays: when their kind 10002 isn't known (`relaysKnown` false: none found and a relay asked for it didn't
 * answer), the relays it names weren't asked and may hold the newest list, so nothing is built.
 * `base`: the list found; `known`: how many public entries (entryCount) the app's list holds now.
 */
export function blockGuard({ asked, answered, heard = answered, relaysKnown, base, known = 0 }) {
  if (!editKnown({ asked, answered, heard, found: !!base })) {
    if (!answered) return "None of your relays answered, so your newest block list isn't known and nothing was changed. Try again when they're reachable."
    if (base && answered * 2 > asked) return "Only one relay answered, so your newest block list isn't known (another may hold a newer copy) and nothing was changed. Try again shortly."
    if (base) return `Only ${answered} of your ${asked} relays answered, so your newest block list isn't known (one that didn't may hold a newer copy) and nothing was changed. Try again when more of them are reachable.`
    return `Only ${answered} of your ${asked} relays answered and none had your block list, so it isn't known whether you have one and nothing was changed. Try again when they're all reachable.`
  }
  if (relaysKnown !== true) return "Your relay list (kind 10002) couldn't be loaded, so the relays that may hold your block list weren't asked and nothing was changed. Try again when they're reachable."
  const have = entryCount(base?.tags)
  if (known > 10 && have < known / 2)
    return `The newest block list your relays have holds only ${have} of the ${known} entries you had (people, words, hashtags and threads). Building on it would drop most of them, so nothing was changed.`
  return ""
}

/** The private part's tags. -> { tags } ("" content: []), or { reason } when the signer can't open it. */
async function openPrivate(ev, crypto, me) {
  const c = typeof ev?.content === "string" ? ev.content.trim() : ""
  if (!c) return { tags: [] }
  if (!crypto) return { reason: "your signer can't open the private part of your block list" }
  try {
    const tags = partTags(isNip04(c) ? await crypto.decrypt04(me, c) : await crypto.decrypt(me, c))
    if (!tags) throw new Error("it isn't a list")
    return { tags }
  } catch (e) { return { reason: `the private part of your block list couldn't be opened (${e?.message ?? e})` } }
}

/**
 * `tags` as a list's new private part, NIP-44 encrypted to the user. Throws when the signer can't, or when its answer
 * can't be published (private-list-part.js sealPart: blank, an error text, the text itself, or it doesn't open again):
 * `refuse`, the signer's own reason when it gave one, and that nothing was changed. Marks on its error (`unreachable`)
 * are kept.
 */
export async function sealedList(tags, { crypto, me, refuse }) {
  let error
  const encrypt = async text => { try { return await crypto.encrypt(me, text) } catch (e) { error = e; throw e } }
  const sealed = await sealPart(tags, false, { encrypt, decrypt: c => crypto.decrypt(me, c) })
  if (sealed) return sealed
  const why = error ? ` (${String(error?.message ?? error).replace(/\.$/, "")})` : ""
  const message = `${refuse}: your signer couldn't encrypt the private part${why}, so nothing was changed.`
  throw Object.assign(new Error(message), typeof error === "object" ? error : null, { message })
}

/**
 * The new list's tags and content after adding (`add`) or taking out one entry: a person (`name` "p") or a muted
 * word ("word"). `same(value)` says which tags are that entry (a person's key or a word in any case). Every other
 * entry, public or private (words, hashtags, threads, other people), is kept as it was. A public entry goes in the
 * tags, which every app reads, the iPhone included; a private one goes in the content, NIP-44 encrypted to the user.
 * Taking it out takes it out of both. When the private part can't be opened, a public change keeps it as it is, and a
 * change that needs it refuses (throws `${refuse}: <reason>.`): a private add, or taking out one that isn't in the
 * public part. `crypto` is the signer's (signer.crypto). -> { tags, content }
 */
export async function editedEntry(base, { name, value, same, add, isPrivate = false, crypto, me, refuse }) {
  const is = t => Array.isArray(t) && t[0] === name && same(String(t[1] ?? ""))
  const inPublic = (base?.tags ?? []).some(is)
  const tags = (base?.tags ?? []).filter(t => !is(t))
  let content = base?.content ?? ""
  const priv = await openPrivate(base, crypto, me)
  const inPrivate = !priv.reason && priv.tags.some(is)
  // Not public and the private part won't open: it can only be in the private part, and republishing that as it is
  // would leave it in force while saying it isn't.
  if (!add && !inPublic && priv.reason) throw new Error(`${refuse.remove}: ${priv.reason}.`)
  if (add && isPrivate) {
    if (priv.reason) throw new Error(`${refuse.addPrivate}: ${priv.reason}.`)
    content = await sealedList([...priv.tags.filter(t => !is(t)), [name, value]], { crypto, me, refuse: refuse.addPrivate })
  } else if (inPrivate) {
    // Public now, or taken out: either way it comes out of the private part.
    content = await sealedList(priv.tags.filter(t => !is(t)), { crypto, me, refuse: add ? "Not saved" : refuse.remove })
  }
  if (add && !isPrivate) tags.push([name, value])
  return { tags, content }
}

/** editedEntry for a person: blocking (`block`) or unblocking `target`, a hex key. -> { tags, content } */
export const editedBlockList = (base, { target, block, isPrivate = false, crypto, me }) =>
  editedEntry(base, { name: "p", value: target, same: v => v.toLowerCase() === target, add: block, isPrivate, crypto, me,
    refuse: { addPrivate: "Couldn't block privately", remove: "Couldn't unblock" } })

/**
 * Block or unblock `target`: find the newest list, edit it, guard it, sign it, send it to the write relays, keep it in
 * Haven's outbox, and show it at once. Throws (and publishes nothing) when the guard refuses or nothing took it.
 * ctx: { vault, signer, session, account }. `ask` and `publish` are for tests. -> { event, relays }
 */
export async function setBlock(ctx, target, { block = true, isPrivate = false, ask, publish } = {}) {
  const me = ctx.session.pubkey
  target = String(target ?? "").toLowerCase()
  if (!HEX64.test(target)) throw new Error("That isn't a profile that can be blocked.")
  if (target === me) throw new Error("You can't block yourself.")
  return publishMuteList(ctx, (base, crypto) => editedBlockList(base, { target, block, isPrivate, crypto, me }), { ask, publish })
}

/**
 * Publish a new kind 10000 that `edit(base, crypto)` (-> { tags, content }) builds on the newest list: find it, guard it, edit
 * it, sign it, send it to the write relays, keep it in Haven's outbox, and show it at once. Throws (and publishes
 * nothing) when the guard or the edit refuses, or no relay took it. Blocking (setBlock) and muted words
 * (muted-words.js) both go through here, one change at a time (in-turn.js). `ask` and `publish` are for tests. -> { event, relays }
 */
export const publishMuteList = (ctx, edit, opts) => inTurn(`10000:${ctx.session.pubkey}`, () => changeMuteList(timedCtx(ctx), edit, opts))

async function changeMuteList(ctx, edit, { ask, publish = (urls, ev) => pool.publish(urls, ev) } = {}) {
  const me = ctx.session.pubkey
  const { read = [], write = [] } = ctx.account.relays
  const found = await findLatestBlockList({ vault: ctx.vault, pubkey: me, relays: uniq([...read, ...write]), ask })
  // Public entries only: the private part's count can't be checked against a base whose private part may not open.
  const known = state.pubkey === me ? state.publicEntries : 0
  const refused = blockGuard({ ...found, known })
  if (refused) throw new Error(refused)
  const { tags, content } = await edit(found.base, ctx.signer.crypto)
  const template = { kind: 10000, created_at: Math.max(now(), (found.base?.created_at ?? 0) + 1), tags, content }
  const event = checkSigned(await ctx.signer.signEvent(template), template, me)
  const { network, local } = publishRelays(write)
  const urls = [...network, ...local]
  const results = await Promise.allSettled(publish(urls, event))
  const relays = results.map((r, i) => ({ url: urls[i], ok: r.status === "fulfilled", message: r.status === "fulfilled" ? r.value : String(r.reason?.message ?? r.reason), local: i >= network.length }))
  if (!relays.some(r => r.ok && !r.local)) throw new Error(`No relay took it (0 of ${network.length}), so nothing changed. Try again.`)
  const stored = await ctx.vault.outbox.event(event)
  if (!stored.ok && !/^duplicate:/.test(stored.message)) throw new Error(`Sent, but your vault refused the block list: ${stored.message}`)
  if (state.pubkey === me) await apply(me, event, ctx.signer.crypto ? { decrypt: c => (isNip04(c) ? ctx.signer.crypto.decrypt04(me, c) : ctx.signer.crypto.decrypt(me, c)) } : null)
  return { event, relays }
}
