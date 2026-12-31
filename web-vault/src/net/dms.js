// Messages: the user's direct messages, as the iPhone app sends and reads them (DMService / NIP17Service).
// Sent as NIP-17: an unsigned kind 14 rumor, sealed in a kind 13 the user signs, gift-wrapped in a kind 1059
// signed by a throwaway key, one wrap to the other person and one to the user (the self-copy the iPhone keeps too).
// Read: kind 1059 wraps addressed to the user, and legacy kind 4 from older clients. Wraps are kept in Haven's
// /chat route (the iPhone's inbox), so they are there offline; kind 4 is not, /chat refuses it.
// Decrypted text is never written in the clear: not to Haven, localStorage or the log. Between reloads the opened
// messages are kept encrypted by the signer to the user's own key (dm-cache.js), so a reload asks once per chunk
// instead of twice per message.
// The text is encrypted and decrypted by the signer: a NIP-07 extension's nip44 / nip04, or a NIP-46 bunker's
// nip44_encrypt / nip44_decrypt / nip04_decrypt (signer/nip46.js bunkerCrypto). The user's key stays with the signer.
import { dmTime } from "./dm-time.js"
import { parseDeletion, parseReaction } from "./msg-reactions.js"
import { finalizeEvent, generateSecretKey, getEventHash, getPublicKey, verifyEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { normalizeURL } from "nostr-tools/utils"
import { deviceKey, routeClient } from "../haven/vault.js"
import { pool, DEFAULT_RELAYS, isLoopback, relayLists, uniq } from "./pool.js"
import { relayDirectory, relayKey, setDirectoryReadRelays } from "./relay-directory.js"
import { extensionCrypto, WRONG_ACCOUNT } from "../signer/nip07.js"
import { canDecrypt } from "../session.js"
import { checkSigned } from "./sync.js"
import { signedByAccountNow } from "./relay-auth.js"
import { AUTH_WAIT, LIVE_RETRY, authedSubscribe, forgetDeclinedAuth, onReadSignedIn, queryWithAuth } from "./dm-read-auth.js"
import { chunkBytesFor, dmCache } from "./dm-cache.js"
import { extraDms } from "./dm-extra-kept.js"
import { inboxReadTo, inboxReadWhole } from "./dm-extra-state.js"
import { settleWatch } from "./settle-early.js"
import { fileContentOf } from "./dm-file.js"
import { liveOpener } from "./dm-live.js"
import { fitsBunker } from "./bunker-size.js"
import { cancelMark, cancelledSince, stopped, untilCancelled } from "../signer/signer-retry.js"
import { messageLine } from "./message-line.js"
import { replyOf, replyTags } from "./dm-reply.js"
import { messageEmojiTags } from "./message-emoji.js"
import { assertNoSecretKey, containsSecretKey, secretKeyError } from "./secret-key-leak.js"
import { dmHiddenPeers } from "./dm-muted.js"
import { clean } from "./clean-mode.js"
import { convHidden, deliverToRoom, isPeerId, isRoom, membersOf, roomNotDelivered, roomOf, sealRoom, sendMembers } from "./dm-room.js"
import { isPublicRelayUrl } from "./public-relay.js"
import { notDeliveredText, RELAY_TIMEOUT } from "./dm-delivery.js"
import { WRAP_WINDOW } from "./wrap-window.js"
import { repeats } from "./dm-repeats.js"
import { closeGap, forgetGaps, gapSince, noteGap, MAYBE_CUT, readBack } from "./dm-read-back.js"

const HEX64 = /^[0-9a-f]{64}$/
const now = () => Math.floor(Date.now() / 1000)
// NIP-59: a seal's and a wrap's created_at is set up to two days in the past, so timing says nothing.
const randomPast = () => now() - Math.floor(Math.random() * 2 * 86400)
const pTag = (tags, not) => (tags ?? []).find(t => t[0] === "p" && HEX64.test(t[1] ?? "") && t[1] !== not)?.[1] ?? null

/** How this session reads and writes message text: its signer's crypto, or { reason } for none. `ext` is for tests. */
export function cryptoFor(session, { ext, signer } = {}) {
  if (!canDecrypt(session)) return { reason: "this sign-in can't decrypt" }
  if (ext) return ext
  if (signer?.crypto) return signer.crypto
  return session.method === "nip07" ? extensionCrypto(session.pubkey) : session.method === "local" ? { reason: "your key isn't unlocked" } : session.method === "app" ? { reason: "the app isn't answering" } : { reason: "your bunker isn't connected" }
}

/** The kind 14 the other person reads (or a kind 15 file message, `tags` its file tags after the p): unsigned, its id
 *  computed like any event's. `peer` is one pubkey, or a room's members (one p each, dm-room.js). */
export function rumorFor(me, peer, content, created_at = now(), { kind = 14, tags = [] } = {}) {
  const rumor = { kind, pubkey: me, created_at, tags: [...[peer].flat().map(pk => ["p", pk]), ...tags], content }
  return { ...rumor, id: getEventHash(rumor) }
}

/**
 * Seal `rumor` for `peer` (the seal is signed by the user through `signer`) and wrap it for `recipient` with a
 * throwaway key. `peer` is who the seal is encrypted to: the other person for their copy, the user for the self-copy.
 * -> the signed kind 1059
 */
export async function wrapFor(rumor, { signer, crypto, me }, peer, recipient = peer) {
  // The words are checked before they are sealed: once encrypted no signer could see a secret key in them.
  assertNoSecretKey(rumor)
  const sealTemplate = { kind: 13, created_at: randomPast(), tags: [], content: await crypto.encrypt(peer, JSON.stringify(rumor)) }
  const seal = checkSigned(await signer.signEvent(sealTemplate), sealTemplate, me)
  const sk = generateSecretKey()
  const key = nip44.getConversationKey(sk, recipient)
  return finalizeEvent({ kind: 1059, created_at: randomPast(), tags: [["p", recipient]], content: nip44.encrypt(JSON.stringify(seal), key) }, sk)
}

/**
 * One signer call. A failure is the signer's, not the message's: marked `refused` (or `unreachable`, from the bunker
 * signer) so `take` can tell it from a message that isn't the user's, and ask again later. A bunker that says "no
 * permission" and a ciphertext it can't open look the same from here; either way the message isn't open yet.
 */
async function signerCall(f) {
  try { return await f() } catch (e) {
    if (e?.unreachable || e?.refused || e?.wrongAccount) throw e
    throw Object.assign(new Error(String(e?.message ?? e)), { refused: true })
  }
}
const passOn = e => { if (e?.unreachable || e?.refused || e?.wrongAccount) throw e; return null }

export { dmTime } from "./dm-time.js"

/**
 * Open a wrap addressed to `me`. -> { id, from, peer, content, at, legacy: false }, or null when it isn't a message
 * for this user: a bad seal signature, a rumor claiming another sender, one that doesn't name the user, a layer that
 * isn't JSON. Throws (`refused` / `unreachable`) when the signer didn't decrypt it.
 */
export async function unwrap(wrap, crypto, me) {
  try {
    if (wrap?.kind !== 1059 || !HEX64.test(wrap.pubkey ?? "")) return null
    const seal = JSON.parse(await signerCall(() => crypto.decrypt(wrap.pubkey, wrap.content)))
    if (seal?.kind !== 13 || !verifyEvent(seal)) return null
    const rumor = JSON.parse(await signerCall(() => crypto.decrypt(seal.pubkey, seal.content)))
    if (![14, 15, 7, 5].includes(rumor?.kind) || rumor.pubkey !== seal.pubkey || typeof rumor.content !== "string") return null
    // Filed by everyone in it but me (dm-room.js): one other person is their pubkey, more is a room. A note to self
    // is me; a rumor that doesn't name me isn't mine.
    const peer = roomOf(rumor, me)
    if (!peer) return null
    // The rumor's own id, as every client computes it (never the id it claims): what a reaction names (msg-reactions.js).
    const rid = getEventHash(rumor)
    // A kind 7 reaction (NIP-25 inside NIP-17) is a chip on the message it names, never a bubble of its own.
    if (rumor.kind === 7) {
      const reaction = parseReaction(rumor)
      return reaction && { id: wrap.id, rid, from: rumor.pubkey, peer, content: "", at: dmTime(rumor.created_at), legacy: false, reaction }
    }
    // A kind 5 takes back the sender's own reactions it names (msg-reactions.js counts it only from their author).
    if (rumor.kind === 5) {
      const deletion = parseDeletion(rumor)
      return deletion && { id: wrap.id, rid, from: rumor.pubkey, peer, content: "", at: dmTime(rumor.created_at), legacy: false, deletion }
    }
    // A kind 15 file message (dm-file.js) is kept as its link with what opens it; one that names no https file isn't a message.
    const content = rumor.kind === 15 ? fileContentOf(rumor) : rumor.content
    if (content === null) return null
    // A reply names its parent's rumor id (dm-reply.js); the screen quotes it.
    const replyTo = replyOf(rumor)
    // The custom emoji its words use (message-emoji.js).
    const emoji = messageEmojiTags(rumor)
    return { id: wrap.id, rid, from: rumor.pubkey, peer, content, at: dmTime(rumor.created_at), legacy: false, ...(replyTo ? { replyTo } : {}), ...(emoji ? { emoji } : {}) }
  } catch (e) { return passOn(e) }
}

/** A legacy kind 4 to or from `me`. -> { id, from, peer, content, at, legacy: true }, null when it isn't the user's,
 *  and throws as unwrap does when the signer didn't decrypt it. */
export async function openLegacy(ev, crypto, me) {
  try {
    if (ev?.kind !== 4) return null
    const peer = ev.pubkey === me ? pTag(ev.tags, me) : ev.pubkey
    if (!peer || (ev.pubkey !== me && pTag(ev.tags) !== me)) return null
    return { id: ev.id, from: ev.pubkey, peer, content: await signerCall(() => crypto.decrypt04(peer, ev.content)), at: dmTime(ev.created_at), legacy: true }
  } catch (e) { return passOn(e) }
}

/** Relays a person's DMs go to, as the iPhone picks them: their kind 10050, else their kind 10002 read list,
 *  else `fallback`. Loopback addresses are dropped: someone else's 127.0.0.1 is this machine. Someone else's lists come
 *  from the one relay directory (relay-directory.js, lane W-L: no DM lookup of its own); your own are asked of
 *  `lookupRelays` here, as your 10050 may name your own local relays, which the directory never keeps. `query` is
 *  for tests (asked directly, as for your own). `again`: looked up now, whatever is kept (every relay failed). */
export async function dmRelaysFor(pubkey, lookupRelays, { fallback = DEFAULT_RELAYS, query, own = false, directory = relayDirectory, again = false } = {}) {
  if (!query && !own && pubkey !== state.pubkey) return directoryDmRelays(pubkey, fallback, directory, again)
  query ??= (r, f, o) => pool.querySync(r, f, o)
  // Every lookup relay gets its full connect: under the quick cap, a list on a relay that opened late was taken for
  // "no list" and the DM went to the fallback, the sender's own relays (Tron, PR #1995 review).
  const evs = await query(uniq(lookupRelays), { kinds: [10050, 10002], authors: [pubkey] }, { maxWait: 6000, quickConnect: false })
  const list = pickDmRelays(evs, pubkey, fallback)
  // Their copy's pick (dmSendRelays): the same order with only public relays, so a 10050 naming only private relays
  // falls through to their 10002 (Apple DMSendRelays.theirs). Kept beside the list; your own copy uses the list itself.
  Object.defineProperty(list, "theirs", { value: pickDmRelays(evs, pubkey, fallback, u => isPublicRelayUrl(u, { plain: true })) })
  // No list found at all: cachedDmRelays must not keep this fallback, the lists may just not have come in yet.
  if (!evs.some(e => e.pubkey === pubkey && (e.kind === 10050 || e.kind === 10002))) Object.defineProperty(list, "unanswered", { value: true })
  return list
}

/** dmRelaysFor for someone else, from the relay directory (which looks a 10050 up again after 24 h): its lists are
 *  public relays already. `inbox` on the list: it is their 10050. */
async function directoryDmRelays(pubkey, fallback, directory, again) {
  const e = await directory.forSend(pubkey, { again })
  const known = e?.status === "list" || e?.status === "none"
  const list = e?.dm?.length ? [...e.dm] : e?.read?.length ? [...e.read] : uniq(fallback)
  Object.defineProperty(list, "theirs", { value: list })
  Object.defineProperty(list, "inbox", { value: !!e?.dm?.length })
  if (!known) Object.defineProperty(list, "unanswered", { value: true })
  return list
}

/** How many relays one wrap goes to (outbox model §3, the same as iPhone/Mac DMSendRelays and Android): 3 of the one
 *  source picked (10050, else 10002 read, else your write relays), in that list's order. More only adds hosts that
 *  see your IP and a copy of the wrap. */
export const DM_SEND_RELAYS = 3
/** A picked list as a send uses it: once each, at most DM_SEND_RELAYS network relays. `keepLocal`: your own copy also
 *  keeps a loopback relay (the Mac's own vault), uncounted; their copy goes only to public relays (public-relay.js):
 *  their 10050/10002 must not point this browser at itself, the home network, CGNAT or the .fips mesh. */
export function dmSendRelays(list, { keepLocal = false } = {}) {
  const clean = l => uniq((l ?? []).map(u => String(u).replace(/\/+$/, "")))
  if (!keepLocal) return clean(list?.theirs ?? list).filter(u => isPublicRelayUrl(u, { plain: true })).slice(0, DM_SEND_RELAYS)
  const urls = clean(list)
  return [...urls.filter(u => !isLoopback(u)).slice(0, DM_SEND_RELAYS), ...urls.filter(isLoopback)]
}

/** dmRelaysFor's choice from the lists found: 10050 inbox, else 10002 read list, else `fallback`. A list counts only
 *  when it names a relay `ok` keeps (by default any but loopback). */
function pickDmRelays(evs, pubkey, fallback, ok = u => !isLoopback(u)) {
  // Safe only because this event came through pool.js (nostr-tools SimplePool passes verifyEvent).
  // If you ever call this with an event from another source, check `signed` first — a forged 10050 picks where DMs go.
  const newest = k => evs.filter(e => e.kind === k && e.pubkey === pubkey).sort((a, b) => b.created_at - a.created_at)[0]
  const inbox = (newest(10050)?.tags ?? []).filter(t => t[0] === "relay" && /^wss?:\/\//.test(t[1] ?? "")).map(t => t[1].replace(/\/+$/, ""))
  const usable = list => uniq(list.filter(ok))
  if (usable(inbox).length) return usable(inbox)
  const general = newest(10002)
  if (general && usable(relayLists(general).read).length) return usable(relayLists(general).read)
  return uniq(fallback)
}

/**
 * The user's own DM inbox relays, without waiting on the slowest lookup relay: dmRelaysFor waits for every relay (up
 * to 6 s), so a new account with no 10050 or 10002 held empty Messages ~9 s (Ted's web check 2026-11-01). Each relay
 * is asked on its own and the list is picked once the round settles (settle-early.js). The full lookup carries on:
 * if a slower relay names inbox relays the early pick missed, `onLater(missed)` is called with them.
 * -> { early: Promise<string[]>, full: Promise<string[]> }
 */
export function ownDmRelays(pubkey, lookupRelays, { onLater = () => {}, query = (r, f, o) => pool.querySync(r, f, o), grace } = {}) {
  const urls = uniq(lookupRelays), found = []
  let settle
  const early = new Promise(r => { settle = r })
  const watch = settleWatch(urls.length, () => settle(pickDmRelays(found, pubkey, [])), grace == null ? {} : { grace })
  const full = Promise.all(urls.map(async url => {
    let evs
    try { evs = await query([url], { kinds: [10050, 10002], authors: [pubkey] }, { maxWait: 6000 }) } catch { return watch.failed() }
    found.push(...evs)
    watch.answered()
  })).then(async () => {
    const list = pickDmRelays(found, pubkey, [])
    const had = new Set(await early)
    const missed = list.filter(u => !had.has(u))
    if (missed.length) onLater(missed)
    return list
  })
  return { early, full }
}

/** Extra DM relays for this browser (e.g. a relay on this machine), from localStorage "nv-dm-relays", comma separated. */
export function extraRelays(storage = globalThis.localStorage) {
  return (storage?.getItem("nv-dm-relays") ?? "").split(",").map(s => s.trim()).filter(u => /^wss?:\/\//.test(u))
}

// Haven's /chat route, opened once per vault like vault.js opens /feed (and reopened like it): the iPhone keeps its
// wraps there.
const chats = new WeakMap()
export function chatStore(vault) {
  if (vault.chat) return vault.chat
  if (!chats.has(vault)) {
    chats.set(vault, routeClient(vault.haven, "/chat", deviceKey()))
  }
  return chats.get(vault)
}

// What the screens read: decrypted messages by id, for one account, in memory (and kept sealed: dm-cache.js). `more`: messages waiting to be
// opened (past the first load's ceiling, or held back live: dm-live.js), which "Open more" opens.
// `reactions`: kind 7 rumors and the kind 5s taking them back, by wrap id (msg-reactions.js), apart from `messages` so
// no list, count or preview sees them.
let state = { pubkey: null, messages: new Map(), reactions: new Map(), note: "", trouble: "", more: 0, tooBig: 0, loaded: false }
const opened = new Set() // wrap ids opened, or found not to be the user's, so a refresh doesn't ask the signer again
const waiting = new Map() // id -> event, not asked yet
const copies = repeats() // wraps of a message that is here already
const tooBig = new Set() // ids a bunker can't be asked about (bunker-size.js): `tooBig` counts them, so a real one isn't missed unsaid
// Inbox relays already read in full for this account: url -> { at, newest } (seconds: when that read began, and the
// newest message it returned). A later look asks only for what is newer (inboxSince), so coming back to Messages
// doesn't download the whole inbox again (perf review 2026-11-28 #1: 3.9 MB a visit). Refresh asks in full.
const readFrom = new Map()
// Where each relay's full read stopped, for the messages older than that (dm-older.js): url -> [until | null] in
// dmFilters' order, null once it sent nothing.
const stoppedAt = new Map()
export const dmStops = url => stoppedAt.get(url) ?? null
/** Every inbox read so far sent only a few messages: seeing that nothing is older costs one short ask each. */
export const dmFewSent = () => stoppedAt.size > 0 && [...stoppedAt.values()].every(s => s.few)
/** What an inbox is asked for: wraps to you, then the legacy messages to and from you. */
export const dmFilters = me => [{ kinds: [1059], "#p": [me], limit: 500 }, { kinds: [4], "#p": [me], limit: 200 }, { kinds: [4], authors: [me], limit: 200 }]
const listeners = new Set()
let kept = null // this account's sealed cache (dm-cache.js), once opened
export const getMessages = () => state
export function onMessages(cb) { listeners.add(cb); return () => listeners.delete(cb) }
const changed = () => { for (const cb of listeners) cb() }

export function resetMessages(pubkey) {
  state = { pubkey, messages: new Map(), reactions: new Map(), note: "", trouble: "", more: 0, tooBig: 0, loaded: false }
  opened.clear(); tooBig.clear(); copies.clear()
  waiting.clear()
  readFrom.clear(); stoppedAt.clear(); forgetGaps()
  kept?.close(); kept = null
  refusals.clear(); silences.clear()
  live.reset()
  forgetDeclinedAuth() // another account's declines aren't this one's
  changed()
}

/** A reaction of yours or its take-back (dm-react.js), shown at once and kept; its wraps are never asked about.
 *  `drop`: it didn't go out, so it goes. */
export function keepOwnReaction(entry, wrapIds = [], { drop = false } = {}) {
  if (state.pubkey !== entry?.from) return
  for (const id of wrapIds) opened.add(id)
  if (drop) state.reactions.delete(entry.id)
  else { state.reactions.set(entry.id, entry); copies.shown(entry); kept?.add(entry) }
  state = { ...state }; changed()
}

/** Wraps opened per round: each costs two signer calls, so a first load of hundreds shows the newest ones first. */
export const OPEN_BATCH = 8
/** How many messages one load (or one "Open more") asks the signer to open, newest first. Each is two requests, and
 *  through a bunker each request is a relay round trip and maybe a prompt, so a bunker gets a lower ceiling. An
 *  extension or a key in this browser opens one in ~2 ms, so it opens a real inbox whole: at 200, chats showed 20 of
 *  their 50 messages until Open more (perf review 2026-11-28 #7). */
export const OPEN_LIMIT = { nip46: 40, other: 1000 }
export const openLimit = session => (session?.method === "nip46" ? OPEN_LIMIT.nip46 : OPEN_LIMIT.other)

const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`
const setMore = () => { state = { ...state, more: waiting.size, tooBig: tooBig.size } }

/** A message the signer refused this many times is settled like one that isn't the user's (a junk wrap no one can
 *  open would otherwise be asked about first on every load, ahead of real messages). Try again resets the count. */
export const MAX_REFUSALS = 2
const refusals = new Map() // id -> times the signer refused it
const silences = new Map() // id -> times no answer came for it: asked after the others, so it can't stay first and hold them up

// The banner's wording is ours alone: a signer's error text never reaches the screen (a hostile bunker could write
// "re-authorise at https://…" into it).
export const TROUBLE_REFUSED = n => `Your signer didn't open ${plural(n, "message")}.`
export const TROUBLE_UNREACHABLE = "Your signer didn't answer, or its relay couldn't be reached."

/**
 * Open `evs` a batch at a time, telling the screens after each batch, at most `limit` of them: never-asked ones first,
 * newest first, then ones the signer refused before. The rest wait for "Open more". -> { added, asked, refused } (`asked`: how
 * many the signer was actually asked about, `refused` how many of them it didn't open)
 * `keep: false`: not put in the sealed cache, which holds only so much and would drop newer messages for these.
 * `bunker`: a message too big to ask a bunker about is settled unasked (bunker-size.js). `quiet`: dm-live.js says what failed.
 * `rest()`: awaited after each batch, so a long look back leaves the page free to draw and type.
 * - not the user's (null): stays in `opened`, never asked again;
 * - one that is here already, in another wrap (dm-repeats.js): the same, and nothing new shows or counts;
 * What the signer didn't open waits on, whoever asked: "Open more" counts it and asks again.
 * - the signer refused: freed to be asked again, until MAX_REFUSALS, then settled; `trouble` says how many;
 * - the signer stopped answering (a bunker that's offline: each request would wait out its timeout): the run stops,
 *   `trouble` says so, and what wasn't asked is asked next time.
 */
async function take(evs, crypto, me, { limit = Infinity, keep = true, rest = null, bunker = false, quiet = false } = {}) {
  let added = 0, refused = 0, asked = 0
  const fresh = []
  for (const ev of evs) {
    if (!ev?.id || opened.has(ev.id) || state.pubkey !== me) continue
    if (bunker && !fitsBunker(ev)) { opened.add(ev.id); waiting.delete(ev.id); tooBig.add(ev.id); continue }
    if (!fresh.some(f => f.id === ev.id)) fresh.push(ev)
  }
  const free = ev => { opened.delete(ev.id); waiting.set(ev.id, ev) }
  const tried = ev => (refusals.get(ev.id) ?? 0) + (silences.get(ev.id) ?? 0)
  fresh.sort((a, b) => tried(a) - tried(b) || (b.created_at ?? 0) - (a.created_at ?? 0))
  const now = fresh.slice(0, limit)
  const { more: moreBefore, tooBig: bigBefore } = state
  for (const ev of fresh.slice(limit)) waiting.set(ev.id, ev)
  for (const ev of now) { waiting.delete(ev.id); opened.add(ev.id) }
  setMore()
  if (state.tooBig !== bigBefore) changed()
  for (let i = 0; i < now.length && state.pubkey === me; i += OPEN_BATCH) {
    const batch = now.slice(i, i + OPEN_BATCH)
    asked += batch.length
    const got = await Promise.all(batch.map(ev => (ev.kind === 4 ? openLegacy(ev, crypto, me) : unwrap(ev, crypto, me)).catch(e => ({ failed: e }))))
    if (state.pubkey !== me) return { added, asked, refused }
    let n = 0, lost = false, wrong = false, repeated = false
    got.forEach((m, j) => {
      const id = batch[j].id
      if (m?.id) {
        const into = m.reaction || m.deletion ? state.reactions : state.messages, was = copies.of(m, into)
        refusals.delete(id); silences.delete(id)
        if (was) { if (keep) kept?.repeat(id, was.id); repeated = true; return }
        into.set(m.id, m); copies.shown(m); if (keep) kept?.add(m); n++
        return
      }
      if (!m?.failed) { if (keep) kept?.junk(id); return } // not the user's: stays in `opened`, and is kept as such
      if (m.failed.wrongAccount) { free(batch[j]); lost = wrong = true; return }
      if (m.failed.unreachable) { free(batch[j]); silences.set(id, (silences.get(id) ?? 0) + 1); lost = true; return }
      refused++
      const times = (refusals.get(id) ?? 0) + 1
      refusals.set(id, times)
      if (times < MAX_REFUSALS) free(batch[j]) // asked again later; at MAX_REFUSALS it stays settled
    })
    added += n
    if (got.some(m => !m?.failed)) live.answered()
    if (lost) {
      for (const ev of now.slice(i + OPEN_BATCH)) free(ev)
      if (!quiet) { state = { ...state, trouble: wrong ? WRONG_ACCOUNT : TROUBLE_UNREACHABLE }; setMore(); changed() }
      return { added, asked, refused, unreachable: true, wrongAccount: wrong }
    }
    if (n || repeated) { state = { ...state }; changed() }
    if (rest) await rest()
  }
  if (quiet && refused) return { added, asked, refused }
  if (refused) state = { ...state, trouble: TROUBLE_REFUSED(refused) }
  setMore()
  if (refused || state.more !== moreBefore) changed()
  return { added, asked, refused }
}

// What arrives live opens by itself (dm-live.js). One for the page: desktop mounts up to four listeners.
const live = liveOpener({ batch: OPEN_BATCH, take, opened, waiting, refusals, silences, show: ({ why, n } = {}) => {
  const other = [TROUBLE_UNREACHABLE, WRONG_ACCOUNT].includes(state.trouble)
  if (why || (why === "" && !other)) state = { ...state, trouble: why === "silent" ? TROUBLE_UNREACHABLE : why === "account" ? WRONG_ACCOUNT : why ? TROUBLE_REFUSED(n) : "" }
  setMore(); changed()
} })
/** After a load or "Open more": nothing went wrong, so live messages go on; if something did, only a signer that opened some. */
const liveAgain = () => { if (!state.trouble) live.answered(); live.go() }

/** Try again: everything not open is asked again, the ones the signer refused (even twice) included. */
export function forgetUnopened() {
  for (const id of opened) if (!state.messages.has(id) && !state.reactions.has(id) && !copies.has(id)) opened.delete(id)
  refusals.clear()
  if (state.trouble) { state = { ...state, trouble: "" }; changed() }
}

// Loading and "Open more" run one at a time, so the same message is never asked about twice at once.
let running = Promise.resolve(), runs = 0
const oneAtATime = f => { runs++; const r = running.then(f, f).finally(() => { runs-- }); running = r.catch(() => {}); return r }
/** A load or an "Open more" is on its way: what it hasn't opened yet isn't in `more` either. */
export const stillOpening = () => runs > 0

/** What may be opened without a tap: the waiting messages the signer hasn't refused, none once it stopped (dm-live.js). */
export const signerStopped = () => live.stopped()
const untried = () => [...waiting.values()].filter(ev => !refusals.has(ev.id))
export const waitingUntried = () => untried().length

/** "Open more": the next `limit` waiting messages, newest first. `auto`: nobody tapped, so only ones not refused yet. */
export function openMore({ session, signer }, { crypto, auto = false } = {}) {
  return oneAtATime(async () => {
    const c = crypto ?? cryptoFor(session, { signer })
    if (c.reason || !waiting.size || state.pubkey !== session.pubkey) return { added: 0, asked: 0 }
    if (state.trouble) { state = { ...state, trouble: "" }; changed() }
    const r = await take(auto ? untried() : [...waiting.values()], c, session.pubkey, { limit: openLimit(session), bunker: session.method === "nip46" })
    if (state.pubkey === session.pubkey) liveAgain()
    return r
  })
}

/** Messages found further back (dm-older.js): opened newest first, at most `limit`, then kept in Haven like any other.
 *  Those past `limit` wait for "Open more". -> { added, asked, fresh } (`fresh`: how many this page hadn't seen) */
export function openOlder({ vault, session, signer }, evs, { crypto, chat, limit = openLimit(session), store = true, rest } = {}) {
  return oneAtATime(async () => {
    const c = crypto ?? cryptoFor(session, { signer }), me = session.pubkey
    const unseen = evs.filter(ev => ev?.id && !opened.has(ev.id) && !waiting.has(ev.id))
    if (c.reason || state.pubkey !== me || !unseen.length) return { added: 0, asked: 0, fresh: 0 }
    // A bunker's messages are kept: each cost the person's other device two requests.
    const r = await take(unseen, c, me, { limit, keep: session.method === "nip46", bunker: session.method === "nip46", rest })
    if (store) (async () => { const s = chat ?? chatStore(vault); for (const w of unseen) if (w.kind === 1059) await s.event(w).catch(() => {}) })()
    return { ...r, fresh: unseen.length }
  })
}

/** Back in front after this long, Messages looks at the relays again (DMService.syncOnForeground's 5 minutes). */
export const RESYNC_AFTER = 5 * 60_000
let lastLoad = -Infinity
let lastLoaded = -Infinity
/** A load for this account finished in the last `within`: a screen opening (the list, then a conversation, then
 *  back) shows what's held and keeps listening instead of asking every relay again. Refresh still asks. */
export const loadedRecently = (pubkey, { clock = Date.now, within = 60_000 } = {}) => state.pubkey === pubkey && state.loaded && clock() - lastLoaded < within
/** What a look at a relay already read in full asks for: messages from WATCH_SINCE before the earlier read began
 *  (or before the newest message it held, if that is earlier: a sender's clock ahead of ours), since a wrap sent after
 *  that read is dated at most two days back (NIP-59). -> a `since`, or undefined for a full read. */
export const inboxSince = prev => (prev ? Math.min(prev.at, prev.newest ?? prev.at) - WATCH_SINCE : undefined)

/** Coming back: true (and the look counted as begun) when no load began in the last `after`; false otherwise, so
 *  two screens coming back together look once. `clock` is for tests. */
export function claimResync({ clock = Date.now, after = RESYNC_AFTER } = {}) {
  if (clock() - lastLoad < after) return false
  lastLoad = clock()
  return true
}

/**
 * Load the user's messages: Haven's /chat first (offline), then the relays, storing new wraps in /chat. `relays` may
 * be a promise (the inbox lookup): Haven's copies open while it is still out.
 * With a signer that can't decrypt, nothing is opened and `note` says why. `query`, `crypto`, `chat` are for tests.
 * -> { stored } wraps newly kept in Haven
 */
export function loadMessages(ctx, relays, opts = {}) {
  return oneAtATime(() => load(ctx, relays, opts).finally(liveAgain))
}

// The DM reads answer AUTH (dm-read-auth.js): a Haven inbox hands its wraps only to its owner. `net` is for tests.
// A bunker account signs in only from `Sign in now` (`button`, Logen df3ddfa2); once it has, the screens look again.
export const readSigning = ctx => ({ sign: (url, template) => authFor(ctx, url)(template), who: ctx.session?.pubkey, authWait: ctx.session?.method === "nip46" ? AUTH_WAIT.nip46 : AUTH_WAIT.other, button: ctx.session?.method === "nip46" })
async function load({ vault, session, signer }, relays, { crypto, net = pool, wait = 8000, chat, clock = Date.now, cache = {}, full = false,
  query = (r, f, o) => queryWithAuth(net, r, f, { ...o, ...readSigning({ session, signer }) }) } = {}) {
  const me = session.pubkey
  lastLoad = clock()
  if (state.pubkey !== me) resetMessages(me)
  if (state.trouble) { state = { ...state, trouble: "" }; changed() }
  const c = crypto ?? cryptoFor(session, { signer })
  if (c.reason) { state = { ...state, note: c.reason, loaded: true }; changed(); return { stored: 0 } }
  const store = chat ?? chatStore(vault)
  if (!kept && cache) await restoreKept(me, c, { chunkBytes: chunkBytesFor(session.method), ...cache })
  const bunker = session.method === "nip46"
  let budget = openLimit(session)
  // A signer that stops answering twice in a row ends this load's opening: every further batch would wait out its
  // timeout (60 s through a bunker) while Try again / Open more queue behind this load, five of them before (bug hunt
  // 2026-11-05 #9). Once is let go, as a bunker that was waking up answers the next batch.
  let strikes = 0
  const spend = r => {
    strikes = r.unreachable ? strikes + 1 : 0
    // The extension on another account: nothing more is asked this load (it would only fail).
    budget = strikes >= 2 || r.wrongAccount ? 0 : budget - r.asked
  }
  // With them, the old-style messages an extra relay had: /chat doesn't take those.
  const here = await Promise.all([store.query({ kinds: [1059], "#p": [me] }).catch(() => []), extraDms(me).all()])
  spend(await take(here.flat(), c, me, { limit: budget, bunker }))
  // What Haven held is on screen: no skeleton while the relays are asked.
  if (state.messages.size && !state.loaded) { state = { ...state, loaded: true }; changed() }
  // The newest message this browser held before the relays are asked: they are read back at least that far.
  // Not by one an extra relay had: that says nothing about how far the inbox was read (dm-extra-state.js).
  const held = Math.min([...state.messages.values()].reduce((n, m) => (m.pending || m.failed ? n : Math.max(n, m.at)), 0), inboxReadTo(me) ?? Infinity)
  let allWhole = true
  relays = await Promise.resolve(relays).catch(() => [])
  let stored = 0
  if (globalThis.navigator?.onLine !== false && relays.length) {
    const urls = uniq(relays)
    // Each relay on its own, so an empty inbox (a new account) shows once enough relays have answered, not after the
    // slowest one's `wait` (settle-early.js); what a later relay sends is opened when it lands. One filter per query:
    // pool.querySync wraps its filter in an array itself, so a list here would reach the relay as
    // ["REQ", id, [f1, f2]], which every relay refuses.
    let turn = Promise.resolve()
    const open = evs => (turn = turn.then(async () => {
      for (const w of evs) if (w.kind === 1059 && !opened.has(w.id) && (await store.event(w).catch(() => ({ ok: false }))).ok) stored++
      spend(await take(evs, c, me, { limit: Math.max(0, budget), bunker }))
    }))
    const watch = settleWatch(urls.length, () => { if (state.pubkey === me && !state.loaded) { state = { ...state, loaded: true }; changed() } })
    const began = Math.floor(clock() / 1000)
    await Promise.all(urls.map(async url => {
      const prev = full ? null : readFrom.get(url)
      const since = inboxSince(prev)
      const f = filter => (since == null ? filter : { ...filter, since })
      // An answer is at most 500, or the relay's own limit: away for longer than that, the rest is asked for too.
      // Read in full, it goes back past a gap an earlier look left, which `held` may be newer than by now.
      const floors = dmFilters(me).map((_, i) => since ?? (held ? Math.min(held - WATCH_SINCE, gapSince(url, i)) : null))
      const got = await Promise.all(dmFilters(me).map((filter, i) => readBack(f(filter), floors[i], page => query([url], page, { maxWait: wait })).catch(() => null)))
      const whole = g => g !== null && !g.short
      // What a cut read left out is read by the next look, or as someone scrolls up (dm-older.js).
      if (state.pubkey === me && floors[0] != null) got.forEach((g, i) => (whole(g) ? closeGap(url, i, floors[i]) : noteGap(url, i, { since: floors[i], until: g?.until ?? null })))
      if (!got.every(whole)) allWhole = false
      if (got.every(g => !g?.length && !whole(g))) return watch.failed()
      const evs = got.flatMap(g => g ?? [])
      // Counted as read only when all three asks were answered to the end: a relay that missed one is read in full next time.
      if (state.pubkey === me && got.every(whole)) {
        const newest = evs.reduce((n, e) => Math.max(n, e.created_at ?? 0), prev?.newest ?? 0)
        readFrom.set(url, { at: began, newest: newest || undefined })
        if (since == null && !stoppedAt.has(url)) stoppedAt.set(url, Object.assign(got.map(g => (g.length ? g.stop : null)), { few: got.every(g => g.length < MAYBE_CUT) }))
      }
      await open(evs)
      watch.answered()
    }))
    if (allWhole && state.pubkey === me) inboxReadWhole(me)
  }
  state = { ...state, loaded: true }; changed()
  lastLoaded = clock()
  return { stored }
}

// The first load for an account opens what was kept (one signer request a chunk): those messages show and are never
// asked about again; a chunk that doesn't open is dropped, and its messages come from their wraps like new ones.
// `cache` holds dm-cache.js options (tests: storage, signedIn); `false` turns it off.
async function restoreKept(me, c, opts) {
  const k = dmCache(me, c, opts)
  kept = k
  const { messages, junk } = await k.restore()
  // The extension was on another account: nothing was opened, saved or wiped; the next load tries again.
  if (k.frozen) { if (kept === k) kept = null; return }
  if (kept !== k || state.pubkey !== me) return
  for (const id of junk) opened.add(id)
  for (const m of messages) {
    for (const id of [m.id, ...(m.also ?? [])]) opened.add(id)
    const into = m.reaction || m.deletion ? state.reactions : state.messages
    // One of its wraps may have come live while this was opening: that one is shown already.
    const was = into.has(m.id) ? null : copies.of(m, into)
    if (was) { was.also.push(...(m.also ?? [])); copies.shown(was) } else if (!into.has(m.id)) { into.set(m.id, m); copies.shown(m) }
  }
  if (messages.length) { state = { ...state, loaded: true }; changed() }
}

/** How far back a live subscription looks: a wrap's created_at is up to two days in the past (NIP-59), so `since`
 *  must reach that far or a relay never pushes a wrap that was just sent. Already-opened ids are skipped. */
export const WATCH_SINCE = WRAP_WINDOW

/** Keep listening for new wraps while a screen is open. `subscribe`, `clock` and `later` are for tests. -> close() */
// The live subscription opens a relay again after it ended (dropped, closed, refused once): dm-read-auth.js LIVE_RETRY.
export function watchMessages({ vault, session, signer }, relays, { crypto, chat, net = pool, clock = () => Date.now(), later, retry = LIVE_RETRY,
  subscribe = (r, f, o) => authedSubscribe(net, r, f, { ...o, ...readSigning({ session, signer }), retry }) } = {}) {
  const me = session.pubkey
  const c = crypto ?? cryptoFor(session, { signer })
  if (c.reason || !relays.length) return () => {}
  const store = chat ?? chatStore(vault)
  const sub = subscribe(uniq(relays), { kinds: [1059, 4], "#p": [me], since: now() - WATCH_SINCE }, {
    onevent: async ev => {
      if (ev.kind === 1059) await store.event(ev).catch(() => {})
      if (!ev?.id || opened.has(ev.id) || state.pubkey !== me) return
      await live.add(ev, { me, method: session.method, crypto: c, clock, ...(later ? { later } : {}) })
    },
  })
  let on = true
  watching++
  return () => { if (on) watching--; on = false; sub.close() }
}
let watching = 0 // screens listening now

/**
 * Messages an extra relay had (dm-extra-relays.js), kept already. Before Messages has loaded nothing is opened: its load
 * finds them here. After it, what is new opens as if it came live, and an old lot as a look further back does. A
 * bunker is only asked while someone listens, and never for the old ones: "Open more" counts those.
 */
export function foundExtra(ctx, evs, { crypto, clock = Date.now } = {}) {
  return running.then(async () => {
    const { session, signer } = ctx, me = session.pubkey, bunker = session.method === "nip46"
    const c = crypto ?? cryptoFor(session, { signer })
    if (c.reason || state.pubkey !== me || !state.loaded) return
    const since = clock() / 1000 - WATCH_SINCE, fresh = watching > 0 ? evs.filter(ev => ev.created_at >= since) : [], ids = new Set(fresh.map(ev => ev.id))
    for (const ev of fresh) live.add(ev, { me, method: session.method, crypto: c, clock }).catch(() => {})
    const old = evs.filter(ev => !ids.has(ev.id))
    if (old.length) await openOlder(ctx, old, { crypto: c, store: false, ...(bunker ? { limit: 0 } : {}) })
  }).catch(() => {})
}

/** A conversation as its screen draws it: with a blocked person, only the user's own messages (their messages are hidden,
 *  as the screen says; bug hunt 2026-11-05 #4). */
export const threadShown = (messages, peer, { blocked = new Set(), me } = {}) => thread(messages, peer).filter(m => m.from === me || !blocked.has(m.from))

/** Conversations, newest first, blocked people and those who wrote a muted word (dm-muted.js) left out.
 *  -> [{ peer, last, count }] */
export function conversations(messages, blocked = new Set()) {
  const hidden = dmHiddenPeers(messages, blocked)
  const byPeer = new Map()
  for (const m of messages.values()) {
    // In a room, a blocked member's own messages are hidden (threadShown), so they never make its last line either.
    if (convHidden(m.peer, hidden) || hidden.has(m.from)) continue
    const c = byPeer.get(m.peer)
    if (!c) byPeer.set(m.peer, { peer: m.peer, last: m, count: 1 })
    else { c.count++; if (m.at > c.last.at) c.last = m }
  }
  return [...byPeer.values()].sort((a, b) => b.last.at - a.last.at)
}

/** One conversation, oldest first. */
export const thread = (messages, peer) => [...messages.values()].filter(m => m.peer === peer).sort((a, b) => a.at - b.at || (a.id < b.id ? -1 : 1))

/**
 * Send `text` to `peer` as NIP-17: their wrap to their DM relays, the self-copy to the user's own DM relays (plus
 * this browser's extra relays) and Haven's /chat. Shown at once in the thread. A note to self is one wrap to my
 * relays. -> { relays: [{ url, ok, message, to: "them" | "me" }] }; throws when none of the recipient's relays
 * took their wrap (the self-copy landing somewhere is not delivery).
 */
// What a failed send says. Our sentences only: a signer's or a relay's own error text never reaches the screen (a
// hostile bunker could write "re-authorise at https://…" into it). An error carrying `fixed` is safe to show.
export const SEND_FAILED = {
  signer: "Your signer didn't seal the message, so it wasn't sent.",
  unreachable: "Your signer didn't answer, or its relay couldn't be reached, so the message wasn't sent.",
  cancelled: "You stopped waiting for your signer, so this message wasn't sent.",
  other: "The message wasn't sent. Try again.",
}
const sendError = message => Object.assign(new Error(message), { fixed: true })
/** What the screen says when a send fails: sendMessage's own sentence, never anyone else's error text. */
export const sendFailure = err => (err?.fixed ? String(err.message) : SEND_FAILED.other)

/**
 * NIP-42 for one DM publish (DMService.publishAuthenticated). A relay that turns the wrap away with "auth-required"
 * (a Haven inbox does, to check who's writing) gets a kind 22242 signed by the sending account. nostr-tools sends the
 * wrap once more after that AUTH is accepted. Only a bare AUTH for this relay is signed: anything else the pool
 * hands over is refused before it reaches the signer. As on the iPhone, the relay learns which account sent the
 * wrap (the wrap itself still doesn't say).
 */
export function authFor(ctx, url) {
  const me = ctx.session.pubkey
  return async template => {
    const tags = template?.tags ?? []
    const relay = tags.find(t => t[0] === "relay")?.[1]
    const challenge = tags.find(t => t[0] === "challenge")?.[1]
    if (template?.kind !== 22242 || template.content !== "" || tags.length !== 2 || typeof challenge !== "string" || !relay || normalizeURL(relay) !== normalizeURL(url))
      throw new Error("not an AUTH for this relay")
    return checkSigned(await ctx.signer.signEvent(template), template, me)
  }
}

// How long one relay gets to take a wrap. A bunker signs an AUTH over its own relay, so it gets longer.
const PUBLISH_WAIT = { nip46: 20_000, other: 8000 }

// nostr-tools 2.25.2 keeps a relay's AUTH promise for the life of its socket, and a sign function that throws (the
// user declines, the bunker errors, authFor refuses the challenge) leaves that promise never settling: every later
// AUTH on the socket waits on it, so every later DM to that relay times out. A relay that failed after we were asked
// to AUTH it is dropped, so the next send opens a fresh socket (Tron, #858). Only that relay. A close we ask for
// isn't reconnected, and it ends the live subscription there too, so dropping one tells the screens to look again
// (onResyncNeeded): otherwise incoming DMs from that relay would go quiet with nothing on screen.
const dropRelay = urls => pool.close(urls)
const resyncListeners = new Set()
/** `cb(urls)` when relays were dropped and the live subscription needs opening again. -> off() */
export function onResyncNeeded(cb) { resyncListeners.add(cb); return () => resyncListeners.delete(cb) }
/** Tell the screens to look again on `urls` (relays they weren't reading: a dropped socket, or an inbox found late). */
export const needResync = urls => { for (const cb of resyncListeners) cb(urls) }
onReadSignedIn(needResync) // `Sign in now` signed in to an inbox a bunker account's reads were held on

// A send shows at once as a "pending:<n>" bubble (the iPhone's optimistic append, DMService sendNIP17DM), becomes the
// real message once one of their relays took it, and stays as a failed bubble (`failed`: our sentence) when none did,
// with `resend` to try it again. Pending and failed bubbles live in memory only, like every message here.
let pendingSeq = 0
const putMessage = (me, id, m) => { if (state.pubkey !== me) return; if (m) state.messages.set(id, m); else state.messages.delete(id); state = { ...state }; changed() }
/** Take a failed bubble away (its "Remove", or before its "Try again" sends it anew). */
export const dropFailed = id => { const m = state.messages.get(id); if (m?.failed) putMessage(state.pubkey, id, null) }

// DM relay lookups, kept for a while per person: every send looked both people up again, and a lookup waits for its
// slowest relay (up to 6 s). Opening a conversation looks them up ahead (warmDmRelays), so Send rarely waits at all.
export const RELAY_CACHE_MS = 10 * 60_000
const relayCache = new Map() // pubkey|fallback -> { at, list: Promise<string[]> }
export function cachedDmRelays(pubkey, lookupRelays, opts = {}, clock = Date.now) {
  // Someone else's: the relay directory keeps them (24 h, a miss 10 min), no second cache here.
  if (!opts.query && !opts.own && pubkey !== state.pubkey) return dmRelaysFor(pubkey, lookupRelays, opts)
  const key = `${pubkey}|${(opts.fallback ?? DEFAULT_RELAYS).join()}` // the inbox's lookup has no fallback, a send's has
  const hit = relayCache.get(key)
  if (hit && clock() - hit.at < RELAY_CACHE_MS) return hit.list
  const list = dmRelaysFor(pubkey, lookupRelays, opts)
  relayCache.set(key, { at: clock(), list })
  const forget = () => { if (relayCache.get(key)?.list === list) relayCache.delete(key) }
  list.then(l => { if (l?.unanswered) forget() }, forget)
  return list
}
export const forgetDmRelays = () => relayCache.clear()
// Your own lists are asked of your relays (and the defaults, while a new account has none): the directory asks
// everyone else's of your read relays and the index relays.
const lookupFor = ctx => { setDirectoryReadRelays(ctx.account.relays.read, { ifNone: true }); return uniq([...ctx.account.relays.read, ...ctx.account.relays.write, ...DEFAULT_RELAYS]) }
/** A conversation opened: look both people's DM relays up now, so its first Send doesn't wait on them. */
export function warmDmRelays(ctx, peer) {
  const lookup = lookupFor(ctx), fallback = ctx.account.relays.write
  for (const pk of uniq([...membersOf(peer), ctx.session.pubkey])) cachedDmRelays(pk, lookup, { fallback, own: pk === ctx.session.pubkey }).catch(() => {})
}

/** The first of `promises` to fulfil; rejects only once all of them have. */
const firstOk = promises => new Promise((ok, no) => {
  let left = promises.length
  if (!left) return no(new Error("no relays"))
  for (const p of promises) p.then(ok, () => { if (--left === 0) no(new Error("none took it")) })
})

/** Why a message to `peer` can't be sent at all, or null: refused before there's a bubble to keep it in. The screen asks
 *  first and leaves the text and photos in the box (web bug hunt 2026-12-22, #18); sendMessage throws the same. */
export function sendRefusal(ctx, peer, text, c = cryptoFor(ctx.session, { signer: ctx.signer })) {
  if (c.reason) return sendError(`Can't send: ${c.reason}`)
  // A secret key in the message: refused before any bubble shows it (net/secret-key-leak.js); the screens keep the words.
  if (containsSecretKey(text)) return secretKeyError()
  const { reason } = isRoom(peer) ? sendMembers(peer, ctx.session.pubkey) : {}
  return reason ? sendError(reason) : null
}

export async function sendMessage(ctx, peer, text, { crypto, query, chat, publish = (urls, ev, opts) => pool.publish(urls, ev, opts), drop = dropRelay, wait, prepare, preview, file = null, room = null, replyTo = null, halted = false, directory } = {}) {
  const mark = cancelMark(), sealing = new AbortController(), signer = untilCancelled(ctx.signer, { signal: sealing.signal })
  const me = ctx.session.pubkey
  const c = crypto ?? cryptoFor(ctx.session, { signer: ctx.signer })
  const refused = sendRefusal(ctx, peer, text, c)
  if (refused) throw refused
  // A room (dm-room.js): its members checked again. `room` is a Try again after a partial send: the same rumor (same
  // id, same time) to the members it missed only, never to the whole room.
  const members = isRoom(peer) ? sendMembers(peer, me) : null
  if (room && (!members || !room.only?.length || !room.only.every(pk => members.includes(pk)))) throw sendError(SEND_FAILED.other)
  const pid = `pending:${++pendingSeq}`
  const at = room?.rumor.created_at ?? now()
  // `replyTo`: the parent's rumor id (dm-reply.js), an e tag on the rumor and a quote on the bubble.
  const re = replyTags(replyTo).length ? { replyTo } : {}
  let shown = { id: pid, from: me, peer, content: preview ?? text, at, legacy: false, pending: true, ...re }
  putMessage(me, pid, shown)
  // `again`: a photo that never uploaded is uploaded again on Try again; once it has, the message with its link is resent.
  // A room bubble keeps who it missed (`missed`, the screen names them) and resends to them alone.
  const fail = (err, content, again = {}) => {
    const failed = err?.cancelled ? SEND_FAILED.cancelled : sendFailure(err)
    putMessage(me, pid, { ...shown, content: again.preview ?? content, pending: false, failed, ...(again.room ? { missed: again.room.only } : {}), resend: () => { dropFailed(pid); return sendMessage(ctx, peer, again.file ? "" : content, { crypto, query, chat, publish, drop, wait, directory, ...re, ...again }) } })
    throw Object.assign(sendError(failed), { failedId: pid }, err?.cancelled ? { cancelled: true } : {})
  }
  // Cancelled while it waited behind another (dm-multi-send.js): kept as "Not sent", nothing uploaded or asked.
  if (halted) return fail(stopped(), text, prepare ? { prepare, preview } : {})
  let content = text
  // What the bubble says for the file once its words are out: (video) for a video (the preview names it), else (photo).
  const word = /\(video\)$/.test(preview ?? "") ? "video" : "photo", fileOnly = `(${word})`
  // A photo goes up first (prepare -> the message with its link): a message naming a link no server holds would
  // reach them dead. Its failure is the screen's own sentence.
  if (prepare) {
    try { const got = await prepare(); if (got && typeof got === "object") file = got; else content = got } catch (e) { return fail(sendError(e?.fixed ? e.message : `The ${word} didn't upload, so nothing was sent.`), text, { prepare, preview }) }
    if (cancelledSince(mark)) return fail(stopped(), content, file ? { prepare: async () => file, preview } : {}) // Try again uses this upload, with its words
  }
  let rumor, saidIt = {} // a file whose words went first: they carry the reply, so its Try again doesn't
  if (room) rumor = room.rumor
  else if (file) {
    // A photo is a kind 15 file message of its own (dm-file.js): its words, if any, go first as a kind 14, and the
    // photo one second after so it sorts below them. A failure past here keeps the upload: Try again resends `file`.
    const words = content.trim()
    if (words) {
      saidIt = { replyTo: null }
      try { await sendMessage(ctx, peer, words, { crypto: c, query, chat, publish, drop, wait, directory, ...re }) } catch (e) { return fail(e, "", { file, preview: fileOnly, ...saidIt }) }
      { const { replyTo: _, ...rest } = shown; putMessage(me, pid, (shown = { ...rest, content: fileOnly })) }
    }
    rumor = rumorFor(me, members ?? peer, file.content, Math.max(at, now()) + (words ? 1 : 0), { kind: 15, tags: [...file.tags, ...(words ? [] : replyTags(replyTo))] })
    content = file.shown
  } else rumor = rumorFor(me, members ?? peer, content, at, { tags: replyTags(replyTo) })
  // A room's Try again keeps its rumor whatever failed: a signer refusal included, it resends to the same people.
  const again = room ? { room } : file ? { file, preview: fileOnly, ...saidIt } : members ? { room: { rumor, only: members } } : {}
  const env = { signer, crypto: c, me }
  const lookup = lookupFor(ctx)
  // Tests hand in `query`: those look up afresh; the app uses the kept lookups.
  const relaysOf = (pk, again = false) => query ? dmRelaysFor(pk, lookup, { query, fallback: ctx.account.relays.write }) : cachedDmRelays(pk, lookup, { fallback: ctx.account.relays.write, own: pk === me, directory, again })
  // Another account is signed in now: the open sockets are its own, so nothing more of this message goes out on them.
  const switched = () => !signedByAccountNow({ pubkey: me })
  const send = (urls, ev, to) => {
    const ms = wait ?? (ctx.session.method === "nip46" ? PUBLISH_WAIT.nip46 : PUBLISH_WAIT.other)
    const asked = new Set() // relays that asked for AUTH on this send
    const onauthFor = url => { const sign = authFor(ctx, url); return t => { asked.add(url); return sign(t) } }
    const each = urls.map(url => Promise.race([publish([url], ev, { onauth: onauthFor(url) })[0], timeout(ms)]))
    const all = Promise.allSettled(each).then(results => {
      const stuck = urls.filter((url, i) => results[i].status === "rejected" && asked.has(url))
      if (stuck.length) {
        try { drop(stuck) } catch {}
        for (const cb of resyncListeners) { try { cb(stuck) } catch {} }
      }
      return results.map((r, i) => ({ url: urls[i], to, ok: r.status === "fulfilled", message: r.status === "fulfilled" ? String(r.value ?? "") : String(r.reason?.message ?? r.reason) }))
    })
    return { first: firstOk(each), all }
  }
  // A person's wrap to their relays, and the second round when none took it (issue 4529): their 10050 looked up once
  // more, and the same signed wrap to the relays on it that weren't tried. Only their 10050 gives a second round.
  const tried = new Map() // pubkey -> the relays their wrap went to
  const toPerson = (list, ev, pk) => {
    const urls = switched() ? [] : dmSendRelays(list)
    tried.set(pk, urls.map(u => relayKey(u) ?? u))
    return send(urls, ev, members ? pk : "them")
  }
  const untried = async pk => {
    if (query || switched()) return []
    const list = await relaysOf(pk, true).catch(() => [])
    return list.inbox ? list.filter(u => !tried.get(pk)?.includes(u)) : []
  }
  const self = peer === me
  let mine, toMe, toThemAll, theirWrapIds = []
  if (members) {
    // A room: every wrap sealed first, one signer request at a time, then each member's wrap to that member's relays.
    const to = room?.only ?? members
    let sealed
    try { sealed = await sealRoom(rumor, to, me, pk => wrapFor(rumor, env, pk)) } catch (e) { return fail(e?.fixed ? e : sendError(e?.wrongAccount ? WRONG_ACCOUNT : e?.unreachable ? SEND_FAILED.unreachable : SEND_FAILED.signer), content, again) }
    toMe = sealed.self
    const mineP = Promise.resolve(relaysOf(me)).catch(() => null)
    let r = await deliverToRoom(sealed.wraps, pk => relaysOf(pk), toPerson)
    if (r.missed.length) {
      const first = r, second = await deliverToRoom(new Map(first.missed.map(pk => [pk, sealed.wraps.get(pk)])), untried, toPerson)
      r = { missed: second.missed, all: Promise.all([first.all, second.all]).then(a => a.flat()) }
    }
    // Sent only when everyone has it (Apple DMRoomDelivery). Otherwise the bubble names who it missed, and Try again
    // goes to them alone. Your own copy waits too: sent earlier, it would show a half-sent message as sent on your
    // other devices.
    if (r.missed.length) return fail(sendError(roomNotDelivered(r.missed, to.length)), content, { room: { rumor, only: r.missed } })
    mine = await mineP
    if (!mine) return fail(sendError(SEND_FAILED.other), content, again)
    toThemAll = r.all
    theirWrapIds = [...sealed.wraps.values()].map(w => w.id)
  } else {
    let theirs, toThem
    try {
      ;[theirs, mine] = await Promise.all([relaysOf(peer), relaysOf(me)])
    } catch { return fail(sendError(SEND_FAILED.other), content, again) }
    try {
      // Both seals at once, as the iPhone makes both wraps concurrently.
      ;[toMe, toThem] = await Promise.all([wrapFor(rumor, env, me), self ? null : wrapFor(rumor, env, peer)])
      if (self) toThem = toMe
    } catch (e) { sealing.abort(); return fail(e?.fixed ? e : sendError(e?.wrongAccount ? WRONG_ACCOUNT : e?.unreachable ? SEND_FAILED.unreachable : SEND_FAILED.signer), content, again) }
    // Their wrap first: the self-copy goes out only once a recipient relay took theirs, so a refused message never
    // comes back from my own relay looking sent. It goes the moment the first one does, not after the slowest.
    // 3 relays of one source each way (W-O5); your own extra DM relays (Settings) are your choice and stay on top.
    const rounds = [self ? send(uniq([...dmSendRelays(mine, { keepLocal: true }), ...extraRelays()]), toThem, "them") : toPerson(theirs, toThem, peer)]
    const took = () => rounds.at(-1).first.then(() => true, () => false)
    const results = () => Promise.all(rounds.map(r => r.all)).then(a => a.flat())
    let delivered = await took()
    if (!delivered && !self) {
      const more = await untried(peer)
      if (more.length) { rounds.push(toPerson(more, toThem, peer)); delivered = await took() }
    }
    if (!delivered) return fail(sendError(notDeliveredText(await results())), content, again)
    toThemAll = results()
    theirWrapIds = [toThem.id]
  }
  const mineUrls = uniq([...dmSendRelays(mine, { keepLocal: true }), ...extraRelays()])
  // Delivered: the bubble is the real message now, under its own copy's wrap id (an echo of that wrap is skipped by
  // id, never matched by text); the rest (other relays, the self-copy, Haven) finishes behind it.
  opened.add(toMe.id); for (const id of theirWrapIds) opened.add(id)
  if (state.pubkey === me) {
    const replied = replyOf(rumor)
    const sent = { id: toMe.id, rid: rumor.id, from: me, peer, content, at: dmTime(rumor.created_at), legacy: false, ...(replied ? { replyTo: replied } : {}) }
    state.messages.delete(pid); state.messages.set(toMe.id, sent); copies.shown(sent); kept?.add(sent); state = { ...state }; changed()
  }
  const mineSend = self ? null : send(mineUrls, toMe, "me")
  const stored = (chat ?? chatStore(ctx.vault)).event(toMe).catch(() => {})
  const relays = [...(await toThemAll), ...(mineSend ? await mineSend.all : [])]
  await stored
  return { relays }
}

const timeout = ms => new Promise((_, reject) => setTimeout(() => reject(new Error(RELAY_TIMEOUT)), ms))

/** "#/dm/<hex>" -> hex, else null. */
export const peerOf = (hash = location.hash) => { const id = /^#\/?dm\/([^?/]+)$/.exec(hash)?.[1] ?? null; return isPeerId(id) ? id : null }

/** The inbox row's last line, as DMInboxView's lastMessagePreview: the first 60 characters, "…" past them, and
 *  "No message content" for an empty message. Links say what they are (message-line.js). */
export function lastPreview(content) {
  // Clean mode masks the row's line only, before the cut, so a word cut short is masked too.
  const t = clean(messageLine(content))
  if (!t) return "No message content"
  const chars = [...t]
  return chars.length > 60 ? chars.slice(0, 60).join("").trim() + "…" : t
}

/** Whether a conversation has a legacy NIP-04 message in it: the thread then says so (DMThreadView's banner). */
export const hasLegacy = rows => rows.some(m => m.legacy)

/** A message to start the box with, from "#/dm/<hex>?text=…" (or the desktop's "#/messages?dm=<hex>&text=…"), as
 *  DMThreadView's initialMessage: typed in for the user to edit or send, never sent by itself. -> { text, hash }
 *  where `hash` is the same address without it, so a reload doesn't type it in again. */
export function dmPrefill(hash = location.hash) {
  const i = hash.indexOf("?")
  if (i < 0) return { text: "", hash }
  const params = new URLSearchParams(hash.slice(i + 1))
  const text = params.get("text") ?? ""
  params.delete("text")
  const rest = params.toString()
  return { text, hash: hash.slice(0, i) + (rest ? `?${rest}` : "") }
}
