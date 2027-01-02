// NIP-29 groups for the signed-in account (groups rebuild W1, RESEARCH/NV_GROUPS_REBUILD_PLAN_2026_12_03.md §3 Web):
// which groups it is in, their names, members and messages, and the REQs on each group relay. Apple twin:
// Services/Groups/GroupService*.swift + GroupSocket.swift (A2 #2940, Tron-reviewed); the same rules here:
// - Which groups: the account's kind 10009 read from its own relays, plus joins and leaves made in this browser
//   until the list catches up (groups-list.js). The last rows shown are saved, so they appear before the network.
// - Connects on sign-in (main.jsx, next to the NIP-42 setup), not when a screen opens (the October Apple bug), and
//   again on account switch, when the tab comes back, and when the browser is online again.
// - NIP-42 is the pool's shared sign-in (relay-auth.js): group relays count as the account's own (setGroupRelays), so
//   a key in the browser signs in by itself, a bunker gets "Sign in now", a read-only account never signs.
// - Every send, join and leave ends in a state the screen can show: sent, or failed with the relay's reason, no
//   connection, or no answer in time. A failed one is withdrawn (forgetAuthRetry), so it can't go out later after a
//   sign-in behind the user's back (Tron, #2940 MUST).
// - A relay whose dial fails is dialled again with backoff; one that drops after it was open is dialled again by the
//   pool (nostr-tools re-fires our REQs on it), and at once when the tab comes back or the browser is online. Our old
//   REQs are closed before each redial of ours (the web form of Tron's #2940 SHOULD 1: nothing piles up per dial).
// - Group events stay here: never written to the vault, the mesh or a blast queue.
import { pool } from "./pool.js"
import { allowAuthRetry, forgetAuthRetry, setGroupRelays, SIGN_IN_FAILED } from "./relay-auth.js"
import { latestList } from "./list-edit.js"
import { checkSigned } from "./sync.js"
import {
  GROUP_KINDS, chatTags, confirmsMember, groupReaction, groupDeletion, reactionTags, reactionDeleteTags, groupHost, groupRef, groupInfo, groupKey, groupMembers, groupMessage,
  GROUP_REF_ERRORS, insertMessage, isAuthRequired, isDuplicate, joinTags, leaveTags, membershipFilter, metadataFilters, relayReason,
} from "./group-ref.js"
import { loadGroupStore, saveGroupStore, tagNames, writeGroupList } from "./groups-list.js"
import { groupHidden, keepUnopenedPrivate, listEntriesRead } from "./groups-list-private.js"
import { voiceParticipants, voiceSupport } from "./groups-voice.js"
import { ADMIN_KINDS, deletedIds } from "./group-admin.js"
import { groupReplyTags } from "./group-reply.js"
import { cappedJson } from "./capped-body.js"
import { relayInfo } from "./relay-page.js"
import { keepInfo } from "./relay-page-store.js"
import { backgroundFilters, bumpMark, historyFilters, loadSyncMarks, saveSyncMarks } from "./group-sync.js"
import { fold, schedule, stopLive } from "./group-fold.js"
import { readsChat } from "./group-page.js"

/** How long a send or leave (10 s) and a join (20 s: the relay answers, then writes its 9000) wait. Tests shorten them. */
export const groupTimings = { send: 10_000, join: 20_000, connect: 5_000, backoffMax: 60_000, nip11: 3_000, parkAfter: 5, markSave: 2_000 }
/** The NIP-11 fetch (tests replace it). */
export const groupNet = { fetch: (...a) => globalThis.fetch(...a) }

export const NOT_CONNECTED = "Not connected to the group's relay."
export const TIMED_OUT = "The group's relay didn't answer."
export const READ_ONLY = "This account can't sign, so it can only read groups."
export const NOT_SIGNED = "Not signed."
export const ACCOUNT_CHANGED = "You switched accounts."
export const NOT_IN_GROUP = "You're not in this group."
export const JOIN_PENDING = "The group's relay took the request, but hasn't added you yet. An admin may need to approve it."
export const JOIN_UNCONFIRMED = "The group's relay took the request, but it doesn't say which key it signs with (NIP-11), so the app can't confirm you were added."
export const asksToSignIn = ref => `${groupHost(ref)} asks you to sign in to show this group.`

// ---- What a send's answer means (pure; GroupSend / GroupJoin on Apple) ----

/**
 * One publish's result -> { state: "sent" } or { state: "failed", reason }. By the time it arrives the pool has already
 * signed in and sent it again once if the relay asked (relay-auth.js), so an auth-required here is final.
 * `r`: { ok, message, noConnection, timeout }.
 */
export function sendOutcome(r, ref) {
  if (r.ok || isDuplicate(r.message)) return { state: "sent" }
  if (r.noConnection) return { state: "failed", reason: NOT_CONNECTED }
  if (r.timeout) return { state: "failed", reason: TIMED_OUT }
  if (isAuthRequired(r.message) || r.message === SIGN_IN_FAILED) return { state: "failed", reason: `${groupHost(ref)} asks you to sign in first.` }
  return { state: "failed", reason: relayReason(r.message) }
}

/**
 * A join (kind 9021): joined only once the relay both took the request and added us (a 9000 naming us, or a 39002
 * listing us); taking the request alone is not membership (a closed group queues it for an admin). `duplicate:` is the
 * relay saying we are in already. Each step returns the new state when it decided something, else null.
 */
const ALREADY_MEMBER = /^[a-z-]+:\s*already a member\b/i

export function joinMachine() {
  let state = "asking", sent = false, member = false, reason = ""
  const go = (next, why = "") => { if (next === state) return null; state = next; reason = why; return state }
  return {
    get state() { return state },
    get reason() { return reason },
    answered(r, ref) {
      if (state !== "asking") return null
      // `duplicate:` (NIP-01), or relay29 v0.5.1's "blocked: already a member": we are in already.
      if (!r.ok && (isDuplicate(r.message) || ALREADY_MEMBER.test(String(r.message ?? "")))) return go("joined")
      const o = sendOutcome(r, ref)
      if (o.state === "failed") return go("failed", o.reason)
      sent = true
      return go(member ? "joined" : "requested")
    },
    memberConfirmed() {
      member = true
      return state === "requested" || (state === "asking" && sent) ? go("joined") : null
    },
    /** `keyless`: the relay named no NIP-11 key, so no 9000/39002 from it could have confirmed the join. */
    expire(keyless = false) {
      if (state === "asking") return go("failed", TIMED_OUT)
      if (state === "requested") return go("failed", keyless ? JOIN_UNCONFIRMED : JOIN_PENDING)
      return null
    },
  }
}

// ---- State ----

// `voice`: the room from the relay-signed 39000 (groups-voice.js voiceSupport), null until one arrives; `voiceHere`: the
// pubkeys of the relay-signed 39004, null until one arrives.
// `metadataTags`: the tags of the relay-signed 39000, so an admin edit (a full 9002) keeps what it doesn't change.
// `peekProblem`: the relay keeps its chat for members (the page of a group you're not in, syncPeek).
const blankGroup = () => ({ peekProblem: "", metadataTags: null, messages: [], reactions: new Map(), reactionDeletes: new Map(), info: null, admins: null, members: null, loaded: false, metadataLoaded: false, problem: "", voice: null, voiceHere: null })
let S = fresh("")
function fresh(me) {
  return {
    me, ctx: null, gen: 0, entries: [], groups: new Map(), outgoing: new Map(), relayErrors: new Map(), listLoaded: false,
    published: null, listChecked: false, reading: null, joining: new Map(), pending: new Set(), store: null,
    signers: new Map(), // relay url -> the pubkey its group events must be signed with (relaySigner)
    infoFailed: new Set(), // relay urls whose NIP-11 couldn't be fetched: asked again only once the relay is reached
    previews: new Map(), // group key -> { ref, n }: a group page open for a group we're not in (previewGroup)
    requests: new Map(), // group key -> { ref, name, at }: a join the relay took but no admin has approved yet
    hideIntent: new Map(), // group key -> closed/private as a create asked, until its 39000 arrives (hiddenGroup)
    chats: new Map(), // group key -> { ref, n }: a joined group's chat open on screen: its full history is read (readGroupChat)
    marks: {}, markTimer: null, // group key -> newest chat time seen here (group-sync.js): where the next visit reads from
  }
}
const links = new Map() // relay url -> { url, relay, subs: Map(key -> { filters, role, ref, sub }), attempt, timer, opening, closed }
const ourClose = new WeakSet() // subscriptions we closed ourselves: their onclose is not a drop
const listeners = new Set()
let emitQueued = false, nextSub = 0, lifecycle = false, forcedTestRelay = false

/** ws:// to this machine, for the local test relay only: a dev build with localStorage `nv-groups-test-relay` = "1",
 *  or a test that calls setGroupsTestRelay. Never from a list on the network (Tron, #2940). */
const allowLoopback = () => {
  if (forcedTestRelay) return true
  try { return import.meta.env?.DEV === true && globalThis.localStorage?.getItem("nv-groups-test-relay") === "1" } catch { return false }
}
const opts = () => ({ allowLoopback: allowLoopback() })
export function setGroupsTestRelay(on) { forcedTestRelay = !!on }
/** How a typed group is read (the Join sheet): the same loopback rule as the list. */
export const groupRefOptions = () => opts()

/** Screens: a copy of what is known now. */
export function getGroups() {
  return {
    me: S.me, entries: S.entries, listLoaded: S.listLoaded, canSign: canSign(),
    groups: S.groups, outgoing: [...S.outgoing.values()], requests: [...S.requests.values()],
    /** The relay's NIP-11 signing key, or "" (the share link's naddr author, net/group-link.js). */
    relayKey: url => S.signers.get(url)?.pk ?? "",
    relay: url => {
      const l = links.get(url)
      if (l?.relay?.connected) return { state: "connected" }
      // Dropped after it was open (the pool is dialling it again by itself), or its last dial failed.
      if (S.relayErrors.has(url) || (l?.relay && !l.opening)) return { state: "down", reason: S.relayErrors.get(url) ?? `Can't reach ${hostOf(url)}.` }
      return { state: "connecting" }
    },
  }
}
/** Calls `cb` after every change (batched). -> unsubscribe. */
export function onGroups(cb) { listeners.add(cb); return () => listeners.delete(cb) }
function emit() {
  if (emitQueued) return
  emitQueued = true
  queueMicrotask(() => { emitQueued = false; for (const cb of [...listeners]) try { cb() } catch {} })
}

const canSign = () => {
  const c = S.ctx
  return !!S.me && !!c?.signer && !c.signer.readOnly && c.session?.method !== "readonly" && c.session?.pubkey === S.me
}
const group = ref => { const k = groupKey(ref); if (!S.groups.has(k)) S.groups.set(k, blankGroup()); return S.groups.get(k) }
const now = () => Math.floor(Date.now() / 1000)

// ---- Start ----

/** main.jsx on every sign-in, account switch and signer change: connects that account's groups. Safe to call often. */
export function startGroups(ctx) {
  const pk = ctx?.session?.pubkey ?? ""
  if (!lifecycle) {
    lifecycle = true
    const again = () => { if (globalThis.document?.visibilityState !== "hidden") for (const l of links.values()) open(l, true) }
    globalThis.addEventListener?.("online", again)
    globalThis.document?.addEventListener?.("visibilitychange", again)
  }
  if (pk !== S.me || !S.ctx) { load(pk, ctx); return }
  S.ctx = ctx
  for (const l of links.values()) open(l)
  if (!S.listChecked && ctx.account && !S.reading) refreshList()
  emit()
}

function load(pk, ctx) {
  const gen = S.gen + 1
  for (const p of S.pending) p.finish({ state: "failed", reason: ACCOUNT_CHANGED })
  for (const l of [...links.values()]) closeLink(l)
  flushMarks()
  S = fresh(pk)
  S.gen = gen
  S.ctx = ctx ?? null
  updateRelayKeys()
  if (pk) {
    S.marks = loadSyncMarks(pk)
    S.store = loadGroupStore(pk, opts())
    S.requests = loadRequests(pk)
    for (const r of S.requests.values()) watchRequest(r)
    apply(S.store.shown)
    if (ctx?.account) refreshList()
  }
  emit()
}

/** Reads the newest 10009 from the account's own relays and shows it, with this browser's joins and leaves on top.
 *  A failed read keeps the saved rows. */
export function refreshList() {
  const gen = S.gen, ctx = S.ctx
  if (!S.me || !ctx?.account || !ctx.vault) return Promise.resolve()
  const run = (async () => {
    let found = null
    try { found = await latestList(ctx, GROUP_KINDS.simpleGroupsList) } catch {}
    if (gen !== S.gen) return
    if (found?.event) {
      const entries = await remoteEntries(found.event)
      if (gen !== S.gen) return
      S.published = found.event
      S.store.setRemote(entries)
      saveGroupStore(S.me, S.store)
    }
    S.listChecked = !!found?.checked
    S.listLoaded = true
    apply(S.store.shown)
    writeList()
  })().finally(() => { if (gen === S.gen) S.reading = null })
  S.reading = run
  return run
}

/** How the 10009's private part is opened (groups-list-private.js): this session's signer, as the account. */
const listCrypto = () => ({ crypto: S.ctx?.signer?.crypto, me: S.me, opts: opts() })
/** `ev`'s groups; when its private part won't open, the private groups held so far stay (keepUnopenedPrivate). */
async function remoteEntries(ev) {
  const { entries, unopened } = await listEntriesRead(ev, listCrypto())
  return unopened ? keepUnopenedPrivate(entries, S.store?.remote, S.published?.tags ?? null, opts()) : entries
}
/** A private or closed group, by what its 39000 says: it goes in the 10009's encrypted part, not the public tags. With
 *  no 39000 yet, what a create asked for (S.hideIntent); else a new join waits in the encrypted part (its name never
 *  goes out in the open before the relay says whether it is private), and one already in the public tags stays there. */
const hiddenGroup = ref => groupHidden(ref, S.groups.get(groupKey(ref))?.info, S.hideIntent.get(groupKey(ref)), S.published?.tags)

/** groups-list.js writes this browser's joins and leaves into the 10009 (W3); a failed write keeps them here. */
function writeList() {
  const gen = S.gen
  Promise.resolve(writeGroupList({ ctx: S.ctx, me: S.me, published: S.published, checked: S.listChecked, store: S.store, hidden: hiddenGroup }))
    .then(async ev => {
      if (!ev || gen !== S.gen) return
      const entries = await remoteEntries(ev)
      if (gen !== S.gen) return
      S.published = ev
      S.store.setRemote(entries)
      saveGroupStore(S.me, S.store)
      apply(S.store.shown)
    }, () => {})
}

// ---- Rows and REQs ----

/** Shows `next`, saves it, and opens or closes REQs to match. */
function apply(next) {
  S.entries = next
  if (S.store) { S.store.setShown(next); saveGroupStore(S.me, S.store) }
  const wanted = new Set(next.map(e => groupKey(e.ref)))
  const kept = new Set([...[...S.joining.values()].flatMap(j => j.keys), ...S.previews.keys(), ...S.requests.keys()])
  for (const l of [...links.values()]) {
    for (const [key, s] of [...l.subs]) {
      if (s.role === "joinWatch" || s.role === "requestWatch" || wanted.has(groupKey(s.ref)) || kept.has(groupKey(s.ref))) continue
      unsubscribe(l, key)
      S.groups.delete(groupKey(s.ref))
    }
  }
  for (const e of next) watch(e.ref, true)
  closeIdleLinks()
  updateRelayKeys()
  emit()
}

/** The metadata REQ for `ref`, and for a group we are in the content REQ: only what's new since the last visit
 *  (group-sync.js), plus the full history while its chat is open (readGroupChat). */
function watch(ref, content) {
  const l = linkFor(ref.relay), k = groupKey(ref)
  group(ref)
  const has = role => [...l.subs.values()].some(s => s.role === role && groupKey(s.ref) === k)
  if (!has("metadata")) subscribe(l, ref, "metadata", metadataFilters(ref))
  if (content && !has("content")) subscribe(l, ref, "content", backgroundFilters(ref, S.marks[k]))
  if (content && S.chats.has(k) && !has("history")) subscribe(l, ref, "history", historyFilters(ref))
  open(l)
}

/** A chat REQ: the background one, the open chat's history, or the open page's of a group we're not in. */
const chatRole = s => s.role === "content" || s.role === "history" || s.role === "peek"

/** The chat of a group we're not in, for its open page only (previewGroup), once its details say it isn't private. It
 *  goes with the page: its messages are dropped, and nothing about it is saved. A group we're in is left to its rows. */
function syncPeek(ref) {
  const k = groupKey(ref), l = links.get(ref.relay), g = S.groups.get(k)
  if (!g || !l || S.entries.some(e => groupKey(e.ref) === k)) return
  const had = [...l.subs].filter(([, s]) => s.role === "peek" && groupKey(s.ref) === k).map(([key]) => key)
  if (S.previews.has(k) && readsChat(false, g.info)) {
    if (!had.length && !g.peekProblem) subscribe(l, ref, "peek", historyFilters(ref))
    return
  }
  for (const key of had) unsubscribe(l, key)
  Object.assign(g, { messages: [], reactions: new Map(), reactionDeletes: new Map(), loaded: false, peekProblem: "" })
}

/** The chat was read up to its newest message: the next visit asks from there (saved a moment later, batched). */
function markRead(ref) {
  const k = groupKey(ref), newest = S.groups.get(k)?.messages.at(-1)?.at
  if (!bumpMark(S.marks, k, newest) || S.markTimer) return
  S.markTimer = setTimeout(flushMarks, groupTimings.markSave)
}
function flushMarks() {
  if (S.markTimer) { clearTimeout(S.markTimer); S.markTimer = null }
  if (S.me) saveSyncMarks(S.me, S.marks)
}

/** After a join: the relay answers REQs it refused before ("not a member"). */
function reopen(ref) {
  const l = links.get(ref.relay), k = groupKey(ref)
  for (const [key, s] of [...(l?.subs ?? [])]) if (s.role !== "joinWatch" && groupKey(s.ref) === k) unsubscribe(l, key)
  group(ref).problem = ""
  watch(ref, true)
}

function linkFor(url) {
  if (!links.has(url)) links.set(url, { url, relay: null, subs: new Map(), attempt: 0, timer: null, opening: null, closed: false })
  return links.get(url)
}

function subscribe(l, ref, role, filters) {
  const key = `g${++nextSub}`
  l.subs.set(key, { filters, role, ref, sub: null })
  if (l.relay?.connected) openSub(l, key)
  return key
}

function openSub(l, key) {
  const s = l.subs.get(key), gen = S.gen
  if (!s || !l.relay) return
  if (s.sub) { ourClose.add(s.sub); try { s.sub.close() } catch {} }
  if (s.folded) { s.folded = false; schedule(l, foldHooks(l)) } // asks on its own again; the live REQ drops it
  // Dialled again: from what has been read since this REQ was first made.
  if (s.role === "content") s.filters = backgroundFilters(s.ref, S.marks[groupKey(s.ref)])
  s.eosed = false
  if (s.role === "history") { s.oldest = Infinity; if (s.asked) group(s.ref).older = null; s.asked = true } // asked again after a drop: group-older.js starts over
  let sub = null
  try {
    sub = l.relay.subscribe(s.filters, {
      onevent: ev => { if (gen === S.gen && l.subs.get(key) === s) receive(ev, s) },
      oneose: () => {
        if (gen !== S.gen || l.subs.get(key) !== s) return
        afterSignIn(l)
        if (chatRole(s)) { group(s.ref).loaded = true; s.eosed = true; if (s.role !== "peek") markRead(s.ref) }
        if (s.role === "metadata") group(s.ref).metadataLoaded = true
        fold(l, key, s, foldHooks(l)) // what comes next arrives on the relay's one live REQ (group-fold.js)
        emit()
      },
      onclose: reason => { if (sub && !ourClose.has(sub) && gen === S.gen) subClosed(l, key, sub, reason) },
    })
  } catch { sub = null }
  s.sub = sub
  if (!sub) dropped(l, "connection failed")
}

/**
 * A relay may answer a REQ made before the sign-in with less and no CLOSED: relay29 and pyramid leave a private group's
 * admins and members (39001/39002) out for a reader they don't know yet. So once this connection's sign-in is accepted,
 * the metadata REQs go out again, once per connection (Apple GroupSocket.resendAfterSignIn). The content REQs don't
 * need it: those relays close them with auth-required, and relay-auth.js re-sends them itself.
 */
function afterSignIn(l) {
  const relay = l.relay, conn = relay?.connectionPromise, gen = S.gen
  if (!conn || !relay.authPromise || l.signedInConn === conn) return
  l.signedInConn = conn
  relay.authPromise.then(() => {
    if (gen !== S.gen || l.relay !== relay || relay.connectionPromise !== conn) return
    for (const [key, s] of l.subs) if (s.role === "metadata") openSub(l, key)
  }, () => {})
}

function unsubscribe(l, key) {
  const s = l.subs.get(key)
  if (!s) return
  l.subs.delete(key)
  if (s.sub) { ourClose.add(s.sub); try { s.sub.close() } catch {} }
  if (s.folded) schedule(l, foldHooks(l))
}

/** What group-fold.js needs from this link, for the account now signed in. */
function foldHooks(l) {
  const gen = S.gen
  return {
    ourClose, live: () => gen === S.gen && !l.closed && links.get(l.url) === l, receive, isConnection: why => CONNECTION.test(why),
    dropped: why => dropped(l, why), reopen: key => openSub(l, key),
  }
}

const CONNECTION = /relay connection|websocket|connection (failed|closed|timed out)|closed by us/i

/** A REQ ended, not by us: the connection went (dial again), or the relay closed it (say why on the row). */
function subClosed(l, key, sub, reason) {
  const s = l.subs.get(key)
  if (!s || s.sub !== sub) return
  s.sub = null
  const why = String(reason ?? "")
  if (CONNECTION.test(why)) return dropped(l, why)
  if (s.role === "joinWatch") return
  if (s.role === "peek") { l.subs.delete(key); group(s.ref).peekProblem = relayReason(why); emit(); return }
  group(s.ref).problem = isAuthRequired(why) || why === SIGN_IN_FAILED ? asksToSignIn(s.ref) : relayReason(why)
  emit()
}

function dropped(l) {
  S.relayErrors.set(l.url, `Can't reach ${hostOf(l.url)}.`)
  emit()
  scheduleRedial(l)
}
const hostOf = url => { try { return new URL(url).host } catch { return url } }

function scheduleRedial(l) {
  // A hidden tab's sockets are parked by the pool (hidden-sockets.js); the tab coming back dials at once (startGroups).
  if (l.timer || l.closed || !links.has(l.url) || globalThis.document?.visibilityState === "hidden") return
  // A relay that failed parkAfter dials in a row is left alone (it was redialled every 60 s for good: groups.0xchat.com,
  // 15 dials and 15 NIP-11 asks in 10 minutes, runtime weight #5) until the tab comes back, the browser is online
  // again, or its chat is opened (each dials once more).
  if (l.attempt >= groupTimings.parkAfter) return
  const delay = Math.min(1000 * 2 ** Math.min(l.attempt, 6), groupTimings.backoffMax)
  l.attempt++
  l.timer = setTimeout(() => { l.timer = null; open(l) }, delay)
}

/**
 * Dials the relay if our REQs on it aren't all live; `now` cuts a backoff wait short (tab back, online again). The
 * REQs of a dropped connection are closed first and opened again on the new one, once each.
 */
function open(l, now = false) {
  if (l.closed || l.opening) return l.opening
  const live = l.relay?.connected && [...l.subs.values()].every(s => s.sub || (s.folded && (l.live || l.foldTimer)))
  if (live) return null
  if (l.timer) { if (!now) return null; clearTimeout(l.timer); l.timer = null }
  const gen = S.gen
  l.opening = (async () => {
    stopLive(l, ourClose)
    for (const s of l.subs.values()) { if (s.sub) { ourClose.add(s.sub); try { s.sub.close() } catch {} } s.sub = null; s.folded = false }
    let relay
    // A relay whose NIP-11 fetch failed is asked again only after a dial gets through: a dead one was asked on every
    // redial (runtime weight #5), and one that came back still names its key.
    const ask = !S.infoFailed.has(l.url)
    try { [relay] = await Promise.all([connect(l.url), ask && relaySigner(l.url)]); if (!ask) await relaySigner(l.url) } catch (err) {
      if (gen === S.gen && !l.closed) dropped(l, String(err?.message ?? err))
      return
    }
    if (gen !== S.gen || l.closed) return
    l.relay = relay
    l.noFold = false
    l.attempt = 0
    S.relayErrors.delete(l.url)
    for (const key of l.subs.keys()) openSub(l, key)
    emit()
  })().finally(() => { l.opening = null })
  return l.opening
}

/** The pool's relay, opened as a write would open it (pool.js publish): a group send must not be skipped by the
 *  cool-down a failed read left behind. */
function connect(url) {
  const was = pool.writeOpen
  pool.writeOpen = true
  try { return pool.ensureRelay(url, { connectionTimeout: groupTimings.connect }) } finally { pool.writeOpen = was }
}

function closeLink(l) {
  l.closed = true
  if (l.timer) clearTimeout(l.timer)
  l.timer = null
  for (const key of [...l.subs.keys()]) unsubscribe(l, key)
  stopLive(l, ourClose)
  links.delete(l.url)
  S.relayErrors.delete(l.url)
}

/** The pool idles the socket itself once nothing is open on it; it is shared, so it is never closed from here. */
function closeIdleLinks() {
  for (const l of [...links.values()]) {
    const sending = [...S.outgoing.values()].some(o => o.ref.relay === l.url && o.state === "sending")
    if (!l.subs.size && !S.joining.has(l.url) && !sending && ![...S.pending].some(p => p.url === l.url)) closeLink(l)
  }
}

/** The relays the account may sign in to for groups: its rows, joins in progress and requests waiting for an admin
 *  (each one a relay the user tapped Join or Request on). A group only previewed is never signed in to. */
function updateRelayKeys() {
  setGroupRelays(S.me, [...S.entries.map(e => e.ref.relay), ...S.joining.keys(), ...[...S.requests.values()].map(r => r.ref.relay)])
}

/**
 * Whom a group relay's own events (39000-39002, 9000) must come from (Tron #2947 SHOULD 2: else anyone could p-tag you
 * in a 9000 on a relay that stores other people's, and a join would report joined): the relay's NIP-11 `self` (else `pubkey`), asked
 * when a relay is dialled; its REQs wait for the answer, at most groupTimings.nip11. A relay that names none (or doesn't
 * answer in time) has no trusted signer until it is asked again (the next dial or join; only a key is kept): its 39000 is shown for the name only, its admins and members aren't shown, and a join
 * there can't be confirmed (no trust on first use: a stranger's 39000 could arrive first).
 */
function relaySigner(url) {
  if (S.signers.has(url)) return S.signers.get(url).ready
  const entry = { pk: "", ready: null }
  S.signers.set(url, entry)
  entry.ready = (async () => {
    let t
    try {
      const http = url.replace(/^ws/i, "http")
      const info = await Promise.race([
        groupNet.fetch(http, { headers: { Accept: "application/nostr+json" } }).then(res => cappedJson(res)), // at most 64 KB
        new Promise((_, no) => { t = setTimeout(() => no(new Error("no answer")), groupTimings.nip11) }),
      ])
      // NIP-11 `self` is the key the relay signs with; `pubkey` is its operator's. Pyramid relays sign 39000 with `self`
      // and name a different operator, so `self` comes first and `pubkey` only for relays that name no `self` (as Android).
      const hex = v => { const k = String(v ?? "").toLowerCase(); return /^[0-9a-f]{64}$/.test(k) ? k : "" }
      const pk = hex(info?.self) || hex(info?.pubkey)
      keepInfo(url, relayInfo(info)) // its name and picture, for "Your group relays"
      if (pk && !entry.pk) entry.pk = pk
      S.infoFailed.delete(url)
    } catch { S.infoFailed.add(url) } finally { clearTimeout(t) }
    // A slow or failed answer isn't kept: the relay is asked again next time (Tron #2947 LOW).
    if (!entry.pk && S.signers.get(url) === entry) S.signers.delete(url)
  })()
  return entry.ready
}

/** A relay-written group event signed by the relay's NIP-11 key. */
const fromRelay = (ev, url) => { const pk = S.signers.get(url)?.pk; return !!pk && ev.pubkey === pk }
/** The relay named its key: memberships it writes can be believed. */
const relayKnown = url => !!S.signers.get(url)?.pk

function receive(ev, s) {
  const ref = s.ref, g = group(ref)
  // A keyless relay's 39000 still names the group (display only); nothing else of its own is believed.
  if (ev.kind !== GROUP_KINDS.chat && ev.kind !== GROUP_KINDS.reaction && ev.kind !== GROUP_KINDS.deletion && ev.kind !== ADMIN_KINDS.deleteEvent && !fromRelay(ev, ref.relay) && !(ev.kind === GROUP_KINDS.metadata && !relayKnown(ref.relay))) return
  switch (ev.kind) {
    case GROUP_KINDS.chat: {
      const m = chatRole(s) && groupMessage(ev, ref, S.me)
      if (!m) return
      if (s.role === "history") s.oldest = Math.min(s.oldest, m.at)
      const next = insertMessage(g.messages, m)
      if (next !== g.messages) { g.messages = next; g.problem = "" }
      S.outgoing.delete(ev.id)
      // Live, after the stored ones: read up to here. (Before EOSE a gap may still be on its way.)
      if (s.eosed && s.role !== "peek") markRead(ref)
      break
    }
    // A chip on the message it names (msg-reactions.js), never a message of its own.
    case GROUP_KINDS.reaction: {
      const r = chatRole(s) && keptReaction(ev, ref)
      if (!r || g.reactions.has(r.id)) return
      g.reactions.set(r.id, r)
      break
    }
    // A take-back: kept as it came; only a reaction's own author's counts (msg-reactions.js takenBack).
    case GROUP_KINDS.deletion: {
      const d = chatRole(s) && groupDeletion(ev, ref)
      if (!d || g.reactionDeletes.has(d.id)) return
      g.reactionDeletes.set(d.id, d)
      break
    }
    case GROUP_KINDS.metadata: {
      // An older 39000 (a REQ asked again answers with what the relay stored) never replaces a newer one.
      if (ev.created_at < (g.metadataAt ?? 0)) return
      const info = groupInfo(ev, ref); if (info) { g.info = info; g.metadataAt = ev.created_at; syncPeek(ref) }
      if (info && fromRelay(ev, ref.relay)) g.metadataTags = ev.tags
      // A private or closed group still in the 10009's public tags moves into its encrypted part.
      // A join not written yet (one that needed the encrypted part and this sign-in couldn't) tries again now it's known.
      if (info && S.listChecked && ((info.isPrivate || info.isClosed) && (S.published?.tags ?? []).some(t => tagNames(t, ref)) ||
        S.store?.joins.some(e => groupKey(e.ref) === groupKey(ref)))) writeList()
      // The voice room only from the relay's own key (a keyless relay's 39000 names the group, nothing more).
      const voice = voiceSupport(ev, ref, S.signers.get(ref.relay)?.pk); if (voice) g.voice = voice
      break
    }
    case GROUP_KINDS.voiceParticipants: { const here = voiceParticipants(ev, ref, S.signers.get(ref.relay)?.pk); if (!here) return; g.voiceHere = here; break }
    case GROUP_KINDS.admins: { const a = groupMembers(ev, ref); if (a) g.admins = a; break }
    case GROUP_KINDS.members: { const m = groupMembers(ev, ref); if (m) g.members = m; confirmJoins(ev, ref); break }
    case GROUP_KINDS.putUser: confirmJoins(ev, ref); break
    // An admin's (or the relay's) message delete: those messages leave the chat (group-admin.js deletedIds).
    case ADMIN_KINDS.deleteEvent: {
      const ids = chatRole(s) ? deletedIds(ev, ref, g.admins, S.signers.get(ref.relay)?.pk) : []
      if (!dropMessages(g, ids)) return
      break
    }
    default: return
  }
  emit()
}

// ---- Sending ----

/** Signs as the account the action started under; null if the signer declined or the account changed meanwhile.
 *  `startGen`: the account generation the action began in; a switch since then signs nothing (Tron #3017 MUST). */
async function sign(kind, content, tags, startGen = S.gen, opts) {
  if (startGen !== S.gen) return null
  const me = S.me, gen = S.gen, ctx = S.ctx
  const template = { kind, content, tags, created_at: now() }
  try {
    const ev = checkSigned(await ctx.signer.signEvent(template, opts), template, me)
    return gen === S.gen && S.ctx?.session?.pubkey === me ? ev : null
  } catch { return null }
}

/** One publish to a group relay -> { ok, message, noConnection, timeout }. The pool's relay.publish is relay-auth.js's
 *  publishSignedIn: an auth-required refusal is signed in and sent again once there. */
async function publishTo(url, event) {
  let relay
  try { relay = await connect(url) } catch { return { ok: false, noConnection: true } }
  const l = links.get(url)
  if (l && l.relay !== relay) open(l, true)
  try { return { ok: true, message: await relay.publish(event) } } catch (err) {
    const message = String(err?.message ?? err)
    if (/^publish timed out/.test(message)) return { ok: false, timeout: true, message }
    if (err?.name === "SendingOnClosedConnection") return { ok: false, noConnection: true, message }
    return { ok: false, message }
  }
}

/**
 * Runs one send, join or leave: publishes `event`, feeds the answer to `step`, and ends it once (decided, deadline, or
 * account switch). A failed one is withdrawn from the pool's sign-in resend. -> the final { state, reason }.
 */
function run(url, event, deadline, { answered, expire, settled }) {
  const gen = S.gen
  return new Promise(resolve => {
    let done = false, timer = null
    const p = { url, finish: r => end(r) }
    function end(r) {
      if (done) return
      done = true
      clearTimeout(timer)
      S.pending.delete(p)
      if (r.state === "failed") forgetAuthRetry(event.id)
      resolve(r)
    }
    p.step = r => { if (!done && r) end(r) }
    S.pending.add(p)
    timer = setTimeout(() => { if (gen === S.gen) p.step(expire()) }, deadline)
    publishTo(url, event).then(r => { if (gen === S.gen) p.step(answered(r)) })
    settled?.(p)
  })
}

/** Signs and sends a chat message. -> null when it went out (its bubble is in `outgoing`), else why nothing was sent. */
/** `mentions`: the people the text names with nostr:nprofile (the @ picker, ChatMentions.jsx), one p tag each.
 *  `replyTo`: the message ({ id, from }) this one answers (group-reply.js: a q, and a p for its author). */
export async function sendGroupMessage(text, ref, { mentions = [], imeta = [], replyTo = null } = {}) {
  const body = String(text ?? "").trim()
  if (!body) return null
  const no = groupSendRefusal(ref)
  if (no) return no
  // `imeta`: a photo's NIP-92 tags (group-photo.js); nothing else rides along.
  const extra = imeta.filter(t => Array.isArray(t) && t[0] === "imeta" && t.length > 1 && t.every(x => typeof x === "string"))
  const reply = groupReplyTags(replyTo, ref.relay, S.me)
  const named = new Set(reply.filter(t => t[0] === "p").map(t => t[1]))
  const ev = await sign(GROUP_KINDS.chat, body, [...chatTags(ref), ...reply, ...mentionTags(mentions).filter(t => !named.has(t[1])), ...extra])
  if (!ev) return NOT_SIGNED
  S.outgoing.set(ev.id, { id: ev.id, ref, text: body, tags: ev.tags, at: ev.created_at, event: ev, state: "sending", reason: "", attempt: 0 })
  emit()
  transmit(ev.id)
  return null
}

/** Why this page can't send in `ref`'s group (read-only, or not in it), or null. Asked before a photo goes up. */
export const groupSendRefusal = ref => !canSign() ? READ_ONLY : !S.entries.some(e => groupKey(e.ref) === groupKey(ref)) ? NOT_IN_GROUP : null

/** React to group message `m` with `emoji` (`custom`: a NIP-30 { code, url }), or take back your reactions `remove`
 *  (their ids). Shown at once; the relay's copy coming back is the same event. -> null when the relay took it, else
 *  why not (and the reaction or take-back is gone again). */
export async function reactInGroup(ref, m, emoji, { custom = null } = {}) {
  if (!canSign()) return READ_ONLY
  if (!m?.id || !m.from || !emoji) return NOT_SIGNED
  const ev = await sign(GROUP_KINDS.reaction, emoji, reactionTags(ref, m, emoji, custom))
  return ev ? quietSend(ref, ev, g => g.reactions, keptReaction) : NOT_SIGNED
}
/** A reaction as the chat keeps it; yours with its whole event, which a signer may want to see when it is taken back. */
function keptReaction(ev, ref) {
  const r = groupReaction(ev, ref)
  return r && ev.pubkey === S.me ? { ...r, event: ev } : r
}
export async function removeGroupReaction(ref, ids) {
  if (!canSign()) return READ_ONLY
  const list = [...new Set(ids ?? [])].filter(id => /^[0-9a-f]{64}$/.test(id))
  if (!list.length) return null
  const deleted = list.map(id => group(ref).reactions.get(id)?.event).filter(Boolean)
  const ev = await sign(GROUP_KINDS.deletion, "", reactionDeleteTags(ref, list), S.gen, { deleted })
  return ev ? quietSend(ref, ev, g => g.reactionDeletes, groupDeletion) : NOT_SIGNED
}
async function quietSend(ref, ev, mapOf, parse) {
  const g = group(ref), item = parse(ev, ref)
  if (item) { mapOf(g).set(item.id, item); emit() }
  const r = await run(ref.relay, ev, groupTimings.send, { answered: x => sendOutcome(x, ref), expire: () => ({ state: "failed", reason: TIMED_OUT }) })
  if (r.state === "sent") return null
  mapOf(g).delete(ev.id); emit()
  return r.reason || TIMED_OUT
}

const mentionTags = pks => [...new Set(pks)].filter(pk => /^[0-9a-f]{64}$/.test(pk ?? "")).map(pk => ["p", pk])

/** Sends a failed message again: the same signed event, so a relay that did get it answers `duplicate:` (sent). */
export function retryGroupMessage(id) {
  const o = S.outgoing.get(id)
  if (!o || o.state !== "failed") return
  allowAuthRetry(id) // a retry may be signed in and sent again like any send (Tron #2947 SHOULD 1)
  o.state = "sending"; o.reason = ""
  emit()
  transmit(id)
}

/** Drops a failed message from the chat. */
export function discardGroupMessage(id) {
  if (S.outgoing.get(id)?.state === "failed") { S.outgoing.delete(id); emit() }
}

function transmit(id) {
  const o = S.outgoing.get(id)
  if (!o) return
  const attempt = ++o.attempt, gen = S.gen
  run(o.ref.relay, o.event, groupTimings.send, {
    answered: r => sendOutcome(r, o.ref),
    expire: () => ({ state: "failed", reason: TIMED_OUT }),
  }).then(r => {
    // Only this attempt: a retry has its own.
    if (gen !== S.gen || S.outgoing.get(id) !== o || o.attempt !== attempt || o.state !== "sending") return
    if (r.state === "sent") {
      const g = group(o.ref), m = groupMessage(o.event, o.ref, S.me)
      if (m) g.messages = insertMessage(g.messages, m) // in the chat now, echoed back or not
      S.outgoing.delete(id)
    } else { o.state = "failed"; o.reason = r.reason }
    emit()
  })
}

/**
 * Asks `ref`'s relay to let us in (kind 9021, with `code` if given) and waits until it both takes the request and adds
 * us; only then is the group added to the rows. Always asks, even for a row we have (the saved list can be ahead of the
 * relay). -> { state: "joined" | "failed", reason }.
 */
export async function joinGroup(given, code) {
  if (!canSign()) return { state: "failed", reason: READ_ONLY }
  // Checked here again: a caller's ref must not bring an unchecked relay in (Tron #2947 LOW 3).
  const checked = groupRef(given?.relay, given?.id, opts())
  if (!checked.ref) return { state: "failed", reason: GROUP_REF_ERRORS[checked.error] ?? GROUP_REF_ERRORS.badRelay }
  const ref = checked.ref
  const gen = S.gen, url = ref.relay, k = groupKey(ref)
  // Signed before the relay is dialled or added to the sign-in list: a declined signature leaves no sign-in behind
  // on a pasted relay (Tron #2947 LOW 4).
  const ev = await sign(GROUP_KINDS.joinRequest, "", joinTags(ref, code))
  if (!ev || gen !== S.gen) return { state: "failed", reason: gen === S.gen ? NOT_SIGNED : ACCOUNT_CHANGED }
  const j = S.joining.get(url) ?? { n: 0, keys: [] }
  j.n++; j.keys.push(k)
  S.joining.set(url, j)
  updateRelayKeys()
  watch(ref, false)
  if (!relayKnown(url)) relaySigner(url) // a relay keyless so far is asked again; the join's deadline still holds
  const l = linkFor(url)
  const watchKey = subscribe(l, ref, "joinWatch", [membershipFilter(ref, S.me, ev.created_at - 30)])
  open(l)
  const machine = joinMachine()
  let result
  {
    const stepped = s => s && (s === "joined" || s === "failed") ? { state: s, reason: machine.reason } : null
    result = await run(url, ev, groupTimings.join, {
      answered: r => stepped(machine.answered(r, ref)),
      // Taken but not approved yet (a closed group, Logen's call 12-04): kept as a request, not a failure, when the relay
      // named its key (only then can its 9000 or 39002 turn the request into the group later).
      expire: () => machine.state === "requested" && relayKnown(url) ? { state: "requested", reason: "" }
        : stepped(machine.expire(!relayKnown(url))) ?? { state: "failed", reason: TIMED_OUT },
      settled: p => { p.ref = ref; p.member = () => p.step(stepped(machine.memberConfirmed())) },
    })
  }
  if (gen !== S.gen) return result
  unsubscribe(l, watchKey)
  j.n--; j.keys.splice(j.keys.indexOf(k), 1)
  if (!j.n) S.joining.delete(url)
  if (result.state === "joined") {
    dropRequest(k)
    S.store.joined({ ref, name: group(ref).info?.name ?? null })
    saveGroupStore(S.me, S.store)
    reopen(ref)
    writeList()
  }
  if (result.state === "requested") addRequest({ ref, name: group(ref).info?.name ?? null, at: ev.created_at })
  apply(S.store.shown)
  return result
}

/** A 9000 naming us, or a 39002 listing us: a join waiting on it is done. */
function confirmJoins(ev, ref) {
  if (!confirmsMember(ev, ref, S.me)) return
  const k = groupKey(ref), joining = [...S.pending].filter(p => p.member && groupKey(p.ref) === k)
  for (const p of joining) p.member()
  // A request an admin has now approved (no join of ours is deciding it right now): it becomes the group.
  const r = S.requests.get(k), gen = S.gen
  if (r && !joining.length) queueMicrotask(() => { if (gen === S.gen && S.requests.get(k) === r) approved(r) })
}

// ---- Requests waiting for an admin (Logen 12-04: a closed group's request stays as "Requested") ----
// Kept in this browser only, never in the 10009: it isn't membership. Each one watches the relay for the 9000 (or a
// 39002) that adds us, from a little before the request, so an approval while the page was closed is found too.

const REQUESTS_KEY = pk => `nv-group-requests-v1:${pk}`
function loadRequests(pk) {
  const out = new Map()
  try {
    for (const r of JSON.parse(globalThis.localStorage?.getItem(REQUESTS_KEY(pk)) || "[]")) {
      const c = groupRef(r?.relay, r?.id, opts())
      if (c.ref && Number.isFinite(r.at)) out.set(groupKey(c.ref), { ref: c.ref, name: typeof r.name === "string" ? r.name : null, at: r.at })
    }
  } catch {}
  return out
}
function saveRequests() {
  if (!S.me) return
  try { globalThis.localStorage?.setItem(REQUESTS_KEY(S.me), JSON.stringify([...S.requests.values()].map(r => ({ relay: r.ref.relay, id: r.ref.id, name: r.name, at: r.at })))) } catch {}
}
function watchRequest(r) {
  const l = linkFor(r.ref.relay), k = groupKey(r.ref)
  watch(r.ref, false)
  if (![...l.subs.values()].some(s => s.role === "requestWatch" && groupKey(s.ref) === k)) subscribe(l, r.ref, "requestWatch", [membershipFilter(r.ref, S.me, r.at - 30)])
  open(l)
}
function addRequest(r) {
  S.requests.set(groupKey(r.ref), r)
  saveRequests()
  updateRelayKeys()
  watchRequest(r)
}
function dropRequest(k) {
  const r = S.requests.get(k)
  if (!r) return
  S.requests.delete(k)
  saveRequests()
  const l = links.get(r.ref.relay)
  for (const [key, s] of [...(l?.subs ?? [])]) if (s.role === "requestWatch" && groupKey(s.ref) === k) unsubscribe(l, key)
  updateRelayKeys()
}
function approved(r) {
  dropRequest(groupKey(r.ref))
  S.store.joined({ ref: r.ref, name: group(r.ref).info?.name ?? r.name ?? null })
  saveGroupStore(S.me, S.store)
  reopen(r.ref)
  writeList()
  apply(S.store.shown)
}

const NOT_A_MEMBER = /^(?:[a-z-]+:\s*)?(unknown member|not a member)\b/i

/** Takes back a request waiting for an admin (kind 9022). Sent -> the row goes; refused -> the row stays and the reason
 *  comes back (forgetRequest removes it here only). */
export async function cancelRequest(ref) {
  if (!canSign()) return { state: "failed", reason: READ_ONLY }
  const k = groupKey(ref), gen = S.gen
  if (!S.requests.has(k)) return { state: "sent" }
  const ev = await sign(GROUP_KINDS.leaveRequest, "", leaveTags(ref))
  if (!ev || gen !== S.gen) return { state: "failed", reason: gen === S.gen ? NOT_SIGNED : ACCOUNT_CHANGED }
  // relay29 never added us, so it refuses the 9022 with "unknown member": nothing is left to take back there.
  const r = await run(ref.relay, ev, groupTimings.send, {
    answered: x => !x.ok && NOT_A_MEMBER.test(String(x.message ?? "")) ? { state: "sent" } : sendOutcome(x, ref),
    expire: () => ({ state: "failed", reason: TIMED_OUT }),
  })
  if (gen === S.gen && r.state === "sent") forgetRequest(ref)
  return r
}

/** Removes a request in this browser without asking the relay. */
export function forgetRequest(ref) {
  dropRequest(groupKey(ref))
  apply(S.entries)
}

// ---- A group page for a group we're not in (one-tap Join, RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md) ----

/**
 * Reads `given`'s name, photo, about, admins and members while its page is open, and its chat once those say it isn't
 * private (syncPeek), so the page can show what the group is before anyone joins. No row, dot or alert comes from it
 * (those read S.entries). Nothing is signed and the relay is not signed in to: a
 * preview publishes nothing. -> release(), for when the page closes.
 */
export function previewGroup(given) {
  const c = groupRef(given?.relay, given?.id, opts())
  if (!c.ref || !S.me) return () => {}
  const ref = c.ref, k = groupKey(ref), gen = S.gen
  const p = S.previews.get(k) ?? { ref, n: 0 }
  p.n++
  S.previews.set(k, p)
  watch(ref, false)
  syncPeek(ref)
  emit()
  let done = false
  return () => {
    if (done || gen !== S.gen) return
    done = true
    if (--p.n > 0) return
    S.previews.delete(k)
    syncPeek(ref) // the chat goes even when a request keeps the details
    apply(S.entries) // closes its REQ unless it's a row, a join or a request by now
  }
}

/**
 * A joined group's chat is on screen: its history, reactions and admins' deletes are read while it stays open (a group
 * not on screen reads only what's new, group-sync.js). A parked relay is dialled again. -> release(), when it closes.
 */
export function readGroupChat(given) {
  const c = groupRef(given?.relay, given?.id, opts())
  if (!c.ref || !S.me) return () => {}
  const ref = c.ref, k = groupKey(ref), gen = S.gen
  const h = S.chats.get(k) ?? { ref, n: 0 }
  h.n++
  S.chats.set(k, h)
  if (S.entries.some(e => groupKey(e.ref) === k)) { watch(ref, true); const l = links.get(ref.relay); if (l) open(l, true) }
  let done = false
  return () => {
    if (done || gen !== S.gen) return
    done = true
    if (--h.n > 0) return
    S.chats.delete(k)
    const l = links.get(ref.relay)
    for (const [key, s] of [...(l?.subs ?? [])]) if (s.role === "history" && groupKey(s.ref) === k) unsubscribe(l, key)
  }
}

/** Sends a kind 9022 and, once the relay takes it, removes the row. A refusal keeps the row and returns the reason. */
export async function leaveGroup(ref) {
  if (!canSign()) return { state: "failed", reason: READ_ONLY }
  const gen = S.gen
  const ev = await sign(GROUP_KINDS.leaveRequest, "", leaveTags(ref))
  if (!ev || gen !== S.gen) return { state: "failed", reason: gen === S.gen ? NOT_SIGNED : ACCOUNT_CHANGED }
  const r = await run(ref.relay, ev, groupTimings.send, {
    answered: x => sendOutcome(x, ref),
    expire: () => ({ state: "failed", reason: TIMED_OUT }),
  })
  if (gen === S.gen && r.state === "sent") forgetGroup(ref)
  return r
}

/** Removes the row in this browser without asking the relay. */
export function forgetGroup(ref) {
  if (!S.store) return
  const k = groupKey(ref)
  S.store.left(ref)
  saveGroupStore(S.me, S.store)
  for (const [id, o] of S.outgoing) if (groupKey(o.ref) === k) S.outgoing.delete(id)
  apply(S.store.shown)
  writeList()
}

// ---- For groups-admin.js (create and admin tools) ----

const dropMessages = (g, ids) => { const n = g.messages.length; if (ids.length) g.messages = g.messages.filter(m => !ids.includes(m.id)); return g.messages.length !== n }

/** The pieces groups-admin.js builds create and the admin tools from; nothing else should use them. */
export const groupAdminKit = {
  canSign, sign, gen: () => S.gen, me: () => S.me, state: ref => S.groups.get(groupKey(ref)) ?? null,
  /** Publishes a signed admin event to `ref`'s relay -> { state: "sent" } | { state: "failed", reason }. `strict`: a
   *  `duplicate:` is a refusal (pyramid answers a 9007 for an id it has, or had, with "duplicate: group already exists").
   *  `extra` ms: more time to answer (a create's signer ask). */
  publish: (ref, ev, { strict = false, extra = 0 } = {}) => run(ref.relay, ev, groupTimings.send + extra, {
    answered: r => strict && !r.ok && isDuplicate(r.message) ? { state: "failed", reason: relayReason(r.message) } : sendOutcome(r, ref),
    expire: () => ({ state: "failed", reason: TIMED_OUT }),
  }),
  /** Signs in to `url` like a join in progress (a create needs AUTH before the group exists); -> release(). */
  hold(url) {
    const gen = S.gen, j = S.joining.get(url) ?? { n: 0, keys: [] }
    j.n++; S.joining.set(url, j); updateRelayKeys()
    return () => { if (gen !== S.gen) return; j.n--; if (!j.n && S.joining.get(url) === j) S.joining.delete(url); updateRelayKeys(); closeIdleLinks() }
  },
  /** A group the relay just made for us: on the rows and in the 10009 at once. */
  added(ref, name, hidden) {
    if (hidden !== undefined) S.hideIntent.set(groupKey(ref), !!hidden)
    S.store.joined({ ref, name: name || null }); saveGroupStore(S.me, S.store); apply(S.store.shown); writeList()
  },
  /** Asks the relay for the group again (after a create or an edit). */
  reopen: ref => reopen(ref),
  dropMessages: (ref, ids) => { if (dropMessages(group(ref), ids)) emit() },
  forget: ref => forgetGroup(ref),
}

/** What group-older.js reads an open chat's older messages with; nothing else should use it. */
export const groupReadKit = {
  gen: () => S.gen, group, emit, receive, relay: ref => links.get(ref.relay)?.relay ?? null,
  history: ref => [...(links.get(ref.relay)?.subs.values() ?? [])].find(s => s.role === "history" && groupKey(s.ref) === groupKey(ref)) ?? null,
}

/** Tests: forget everything. */
export function resetGroups() {
  load("", null)
  listeners.clear()
  forcedTestRelay = false
}
