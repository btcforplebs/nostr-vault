// Signing in to the user's own relays (NIP-42) on feed, list and post traffic: W-O9 of
// RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md. Logen's rule (2026-11-29, question 1):
// - only relays in the user's own lists: Your relays (their kind 10002) and Messages (their kind 10050). Never a
//   look-up relay, never someone else's relay: a relay outside both lists is never signed in to here;
// - with a key in the app (a browser extension or a key kept here) it is automatic;
// - with a bunker (NIP-46) every sign-in is a prompt on the user's other device, so nothing is asked automatically.
//   The relay is marked "asked" in relay-status.js and the Relays page offers `Sign in now` (signInNow). One other
//   tap asks too: Create on a new group, for its own relay only (allowSignerAsk).
//
// The rule from dm-read-auth.js: one sign-in per connection, never a loop. One AUTH is tried per connection, whatever
// the challenge, and shared by every REQ and EVENT on it; a REQ or EVENT the relay refused is sent once more after the
// relay's OK, and never again: a relay that still says auth-required gets its refusal passed to the caller. A
// connection whose AUTH failed isn't tried again; a reconnect is a new connection and may try once. A sign-in the
// user declined isn't asked again for that relay until `Sign in now`.
//
// DM reads and sends (kinds 4 and 1059) keep their own sign-in (dm-read-auth.js, dms.js authFor) and are left to it;
// with a bunker the DM reads wait for `Sign in now` too, which re-sends them (resendHeldReads).
// Nothing here opens a socket except signInNow, which the user asked for. The result goes to relay-status.js.
import { makeAuthEvent } from "nostr-tools/nip42"
import { verifyEvent } from "nostr-tools/pure"
import { normalizeURL } from "nostr-tools/utils"
import { asksSignIn, plainReason } from "./auth-wording.js"
import { relaySignIn } from "./relay-status.js"
import { AUTH_WAIT, CHALLENGE_WAIT, resendHeldReads } from "./dm-read-auth.js"

/** How a REQ ends when its relay wanted a sign-in we couldn't make (the words nostr-tools uses for it too). */
export const SIGN_IN_FAILED = "auth was required and attempted, but failed"
/** Marks a REQ re-sent after a sign-in: it is never re-sent again. */
const RESENT = Symbol("re-sent after sign-in")
const DM_KINDS = new Set([4, 1059])

const norm = u => { try { return normalizeURL(u) } catch { return "" } }
const sleep = ms => new Promise(r => setTimeout(r, ms))
function within(ms, work) {
  let t
  return Promise.race([work, new Promise((_, reject) => { t = setTimeout(() => reject(new Error("sign-in not answered")), ms) })]).finally(() => clearTimeout(t))
}

// Who is signed in. Until main.jsx hands over the signer, the active account from localStorage, so the account's own
// lists that arrive at boot (sync.js fetchAccount runs before the first render) are already recognised as its own.
const bootPubkey = () => { try { return JSON.parse(globalThis.localStorage?.getItem("nv-session") ?? "null")?.pubkey ?? "" } catch { return "" } }
let me = bootPubkey(), session = null, signer = null
const blankLists = () => ({ relays: { at: -1, urls: new Set() }, messages: { at: -1, urls: new Set() } })
let lists = blankLists()
const declined = new Set() // relays whose sign-in the signer didn't sign: quiet until signInNow
const tries = new WeakMap() // relay -> { conn, who, p }: the one sign-in on its current connection
const held = new Map() // relay url -> Set of REQs waiting for `Sign in now` (bunker accounts)
// relay url -> Map of event id -> EVENT a bunker account's relay refused before `Sign in now`: sent once more on the
// tap, so a post made before the sign-in still lands (gap 3 of RESEARCH/NV_NIP42_AUTH_REQUIRED_2026_12_07.md).
// Its publish has already failed for the caller; a send the caller withdrew (forgetAuthRetry) isn't sent.
const heldPosts = new Map()
const HELD_POSTS_MAX = 50 // per relay; the oldest is dropped
// Group relays (groups rebuild W1): the relays of the account's kind 10009 groups and of a join in progress count as
// its own lists, so they are signed in to by the same rules (Apple GroupRelayKeys.swift). Keyed by account: another
// account's group relays never count. This applies to every socket to such a relay, not only the groups' own.
let groupRelays = { pk: "", urls: new Set() }
// EVENTs whose send, join or leave has already failed (groups.js): never sent again after a sign-in, so a leave that
// showed "failed" can't take the user out behind their back (Tron, #2940 MUST). Oldest dropped past WITHDRAWN_MAX.
const withdrawn = new Set()
const WITHDRAWN_MAX = 500

// An account switch or sign-out: pool.js closes every socket signed in (or signing in) as the account before, so no
// group, DM or own-relay connection stays signed in as it (NIP-42 has no sign-out: only a new connection is clean).
const accountListeners = new Set()
let leftAccount = false // an account was signed in before: from then on only the one signed in now may sign in
/** pool.js: `cb()` after the signed-in account changes (switch or sign-out); it returns the relays it dropped.
 *  -> unsubscribe. */
export function onAccountChange(cb) { accountListeners.add(cb); return () => accountListeners.delete(cb) }
/** pool.js, before any AUTH goes out on any path (this file, dm-read-auth.js, a publish's onauth): it must be signed
 *  by the account signed in now. A sign-in that began before a switch and finished after it never goes out. */
export const signedByAccountNow = ev => ev?.pubkey === me || (!me && !leftAccount)

/** main.jsx: the account signed in now and its signer (null when signed out). A new account starts afresh. */
export function setRelayAuth({ session: s = null, signer: g = null } = {}) {
  const pk = s?.pubkey ?? "", changed = pk !== me
  if (changed) { if (me) leftAccount = true; lists = blankLists(); declined.clear(); held.clear(); heldPosts.clear(); withdrawn.clear(); signerAsks.clear() }
  me = pk; session = s; signer = g
  if (!changed) return
  const dropped = new Set()
  for (const cb of [...accountListeners]) try { for (const u of cb() ?? []) dropped.add(u) } catch {}
  // The new account's bunker may listen on a relay the old account had signed in on: its listener went with that
  // socket, and nostr-tools' BunkerSigner never re-opens it by itself (Tron, #3023), so it is opened again here.
  if (dropped.size) g?.reopen?.([...dropped])
}

/** pool.js shows every event that comes in or goes out: the user's own kind 10002 or 10050 (newest wins) is a list. */
export function sawEvent(ev) {
  if (ev?.kind !== 10002 && ev?.kind !== 10050) return
  if (!me || ev.pubkey !== me || !Array.isArray(ev.tags)) return
  const which = ev.kind === 10002 ? "relays" : "messages", tag = ev.kind === 10002 ? "r" : "relay"
  if (!(ev.created_at > lists[which].at)) return
  const urls = ev.tags.filter(t => t[0] === tag && /^wss?:\/\//.test(t[1] ?? "")).map(t => norm(t[1])).filter(Boolean)
  lists[which] = { at: ev.created_at, urls: new Set(urls) }
}

/** groups.js: the group relays `pk` may sign in to (its 10009 rows and joins in progress). -> whether it changed. */
export function setGroupRelays(pk, urls) {
  const next = new Set((urls ?? []).map(norm).filter(Boolean))
  if (pk === groupRelays.pk && next.size === groupRelays.urls.size && [...next].every(u => groupRelays.urls.has(u))) return false
  groupRelays = { pk: pk ?? "", urls: next }
  return true
}

/** In Your relays or Messages, or a relay of one of the account's groups. */
export const isOwnRelay = url => {
  const k = norm(url)
  return !!k && (lists.relays.urls.has(k) || lists.messages.urls.has(k) || (!!me && groupRelays.pk === me && groupRelays.urls.has(k)))
}

/** groups.js: event `id` failed for the user (send, join or leave): if a relay refused it with auth-required, it is not
 *  sent again after the sign-in (publishSignedIn). Apple: WebSocketClient.forgetAuthRetry. */
export function forgetAuthRetry(id) {
  if (!id) return
  withdrawn.add(id)
  if (withdrawn.size > WITHDRAWN_MAX) withdrawn.delete(withdrawn.values().next().value)
}
/** groups.js: event `id` is being sent again on purpose (Retry): it may be signed in and re-sent like any send. */
export function allowAuthRetry(id) { withdrawn.delete(id) }
/** The message a withdrawn EVENT's publish ends with, instead of being sent again. */
export const WITHDRAWN = "withdrawn: it had already failed, so it wasn't sent again after the sign-in"

/** How this relay gets signed in to: "auto", "button" (a bunker: the user taps Sign in now), or null (never). */
export function signInMode(url) {
  if (!me || !signer || signer.readOnly || session?.method === "readonly" || session?.pubkey !== me) return null
  if (!isOwnRelay(url)) return null
  return session.method === "nip46" ? "button" : "auto"
}
/** For the Relays page: show `Sign in now` for this relay. */
export const canSignInNow = url => signInMode(url) === "button" || (signInMode(url) === "auto" && declined.has(norm(url)))

// The relay sends its challenge on connect; a CLOSED can beat it by a moment (as dm-read-auth.js challengeOf).
async function challengeOf(relay) {
  for (let i = 0; i * 50 < CHALLENGE_WAIT && !relay.challenge; i++) await sleep(50)
  return relay.challenge
}

/** The signed AUTH must be exactly the one asked for, by this account. */
function checkAuth(ev, url, challenge, who) {
  const tags = ev?.tags ?? []
  const ok = ev?.kind === 22242 && ev.content === "" && ev.pubkey === who && verifyEvent(ev) &&
    tags.some(t => t[0] === "challenge" && t[1] === challenge) && tags.some(t => t[0] === "relay" && norm(t[1]) === url)
  if (!ok) throw new Error("the signer sent back something other than this sign-in")
  return ev
}

/** One sign-in on the relay's current connection, shared by everything on it. -> whether it is signed in. */
function signOnce(relay) {
  const conn = relay.connectionPromise, url = norm(relay.url)
  if (!conn) return Promise.resolve(false)
  const t = tries.get(relay)
  if (t?.conn === conn) return t.who === me ? t.p : Promise.resolve(false) // signed in as another account: can't again
  const who = me, g = signer, wait = session?.method === "nip46" ? AUTH_WAIT.nip46 : AUTH_WAIT.other
  const p = (async () => {
    // Something else on this connection (a DM read) already sent its AUTH: nostr-tools keeps one; use its answer.
    if (relay.authPromise) {
      try { await within(wait, relay.authPromise); relaySignIn(url, "signed-in"); return true } catch { return false }
    }
    const challenge = await challengeOf(relay)
    if (!challenge || relay.connectionPromise !== conn) return false
    relaySignIn(url, "asked", "signing in")
    let signed
    try { signed = checkAuth(await within(wait, g.signEvent(makeAuthEvent(relay.url, challenge))), url, challenge, who) }
    catch { declined.add(url); relaySignIn(url, "declined"); return false }
    // The account changed while it signed: nothing goes out, and the connection, still signed in as no one, is free
    // for the new account's own sign-in (pool.js refuses this AUTH too, on every path).
    if (who !== me) { if (tries.get(relay)?.p === p) tries.delete(relay); return false }
    try { await within(wait, relay.auth(async () => signed)); relaySignIn(url, "signed-in"); return true }
    catch (err) { relaySignIn(url, "refused", String(err?.message ?? err)); return false }
  })()
  tries.set(relay, { conn, who, p })
  return p
}

const dmOnly = filters => Array.isArray(filters) && filters.length > 0 && filters.every(f => Array.isArray(f?.kinds) && f.kinds.length > 0 && f.kinds.every(k => DM_KINDS.has(k)))

/**
 * pool.js's relay.subscribe: `open(filters, params)` opens the REQ, and calls params.onclose(reason, byRelay). A REQ the
 * relay closes with auth-required is answered by mode: "auto" signs in once and re-sends it; "button" holds it until
 * `Sign in now` (a one-shot read still ends on its own EOSE timer); otherwise the close goes to the caller as it came.
 * -> the subscription the caller holds: closing it closes the re-sent REQ too.
 */
export function subscribeSignedIn(relay, filters, params, open) {
  if (!params || params[RESENT] || dmOnly(filters)) return open(filters, params)
  let state = "live", again = null // live -> waiting (signing in, or held) -> resent | done
  const url = norm(relay.url)
  const end = reason => {
    if (state === "done") return
    state = "done"
    held.get(url)?.delete(resend)
    params.onclose?.(reason)
  }
  // Once only, on the relay the sign-in went through (a `Sign in now` may have opened a fresh one).
  function resend(target) {
    if (state !== "waiting") return
    state = "resent"
    held.get(url)?.delete(resend)
    try { again = target.subscribe(filters, { ...params, [RESENT]: true, onclose: end }) } catch (err) { state = "waiting"; end(String(err?.message ?? err)) }
  }
  const sub = open(filters, {
    ...params,
    onclose: (reason, byRelay) => {
      if (state !== "live") return
      const mode = byRelay && asksSignIn(reason) ? signInMode(url) : null
      if (!mode || declined.has(url)) return end(reason)
      state = "waiting"
      if (mode === "button") {
        relaySignIn(url, "asked", "tap Sign in now")
        if (!held.has(url)) held.set(url, new Set())
        held.get(url).add(resend)
        return
      }
      // The re-sent REQ gets its own EOSE wait: the first one's timer would end a one-shot read during the sign-in.
      clearTimeout(sub?.eoseTimeoutHandle)
      signOnce(relay).then(ok => { if (ok) resend(relay); else end(SIGN_IN_FAILED) }, () => end(SIGN_IN_FAILED))
    },
  })
  // Only a REQ this file took over is closed differently; any other close is nostr-tools' own, as before.
  const close = sub.close.bind(sub)
  sub.close = reason => {
    if (again) return again.close(reason)
    if (state === "waiting") return end(reason ?? "closed by caller")
    return close(reason)
  }
  return sub
}

/**
 * pool.js's relay.publish: `send(event)` sends it. An EVENT refused with auth-required on an "auto" relay is sent once
 * more after the sign-in's OK; otherwise the refusal goes to the caller (a bunker relay is marked for Sign in now).
 */
export function publishSignedIn(relay, event, send) {
  // A list going out counts only once its signature checks out: a forged 10002 handed to publish must not add a
  // relay to the ones signed in to (Tron, #2807). Incoming events are verified by the pool before onevent.
  // Checked on a plain copy: nostr-tools caches "verified" on the event object itself, and a copy made with {...ev}
  // carries that mark over to whatever fields it was given.
  if ((event?.kind === 10002 || event?.kind === 10050) && verifyEvent(JSON.parse(JSON.stringify(event)))) sawEvent(event)
  return send(event).catch(async err => {
    if (!asksSignIn(err?.message)) throw err
    // A message's own sign-in is nostr-tools' (dms.js onauth), which knows only the plain wording.
    if (DM_KINDS.has(event?.kind)) throw isOwnRelay(relay.url) ? new Error(plainReason(err.message)) : err
    const url = norm(relay.url), mode = signInMode(url)
    const ask = mode === "button" ? takeSignerAsk(event?.id, url) : null
    if (ask) return askThenResend(relay, url, event, send, ask)
    if (mode === "button") { holdPost(url, event); relaySignIn(url, "asked", "tap Sign in now") }
    if (mode !== "auto" || declined.has(url)) throw err
    if (!(await signOnce(relay))) throw err
    // Its send, join or leave may have failed while the sign-in ran (a deadline, the user gave up): not sent again.
    if (withdrawn.has(event?.id)) throw new Error(WITHDRAWN)
    return send(event)
  })
}

// A tap on Create (Logen 2027-01-02): a bunker account's 9007 may ask its signer once, on the group's own relay only,
// then the 9007 goes out once more on the same connection; the same rule as `Sign in now`, for this one event. Nothing
// else ever asks: a mark is for one event id and one relay, and it is used up by the first refusal, signed or not.
// Apple: GroupService+Admin.swift; Android: GroupAdmin.kt. RESEARCH/NV_GROUP_CREATE_SIGNIN_AND_PICTURE_2027_01_02.md §1.
const signerAsks = new Map() // event id -> { url, onAsk }
/** What a create says when its signer didn't sign the sign-in (declined, or no answer in time). */
export const CREATE_SIGN_IN_NEEDED = "This relay needs you to sign in first. Approve it in your signer app, then tap Create again."
/** groups-admin.js, for the 9007 of a tap on Create: if `url` refuses `id` with auth-required, the signer is asked once
 *  (`onAsk()` says so) and the event sent once more. -> forget(), called once the create's send has ended. */
export function allowSignerAsk(id, url, onAsk) {
  const key = norm(url)
  if (!id || !key) return () => {}
  const mark = { url: key, onAsk }
  signerAsks.set(id, mark)
  return () => { if (signerAsks.get(id) === mark) signerAsks.delete(id) }
}
function takeSignerAsk(id, url) {
  const mark = id ? signerAsks.get(id) : null
  if (!mark || mark.url !== url) return null
  signerAsks.delete(id)
  return mark
}
async function askThenResend(relay, url, event, send, ask) {
  declined.delete(url) // the tap is the user asking, as `Sign in now` is
  // An earlier tap's ask on this connection that the signer didn't sign sent no AUTH (relay.authPromise is unset), so
  // this tap may ask again on it; one whose AUTH the relay refused can't be tried again on this connection.
  const t = tries.get(relay)
  if (t?.conn === relay.connectionPromise && t.who === me && !relay.authPromise && !(await t.p) && tries.get(relay) === t) tries.delete(relay)
  try { ask.onAsk?.() } catch {}
  if (!(await signOnce(relay))) throw new Error(relay.authPromise ? SIGN_IN_FAILED : CREATE_SIGN_IN_NEEDED)
  if (withdrawn.has(event?.id)) throw new Error(WITHDRAWN)
  return send(event)
}

function holdPost(url, event) {
  if (!event?.id) return
  if (!heldPosts.has(url)) heldPosts.set(url, new Map())
  const m = heldPosts.get(url)
  m.delete(event.id)
  m.set(event.id, event)
  if (m.size > HELD_POSTS_MAX) m.delete(m.keys().next().value)
}

// After `Sign in now` on `relay`: each held EVENT goes out once, through the relay's own publish (so a refusal again
// is held again for the next tap, never resent in a loop). Withdrawn ones are dropped. -> the sends, for tests.
function resendHeldPosts(url, relay) {
  const m = heldPosts.get(url)
  heldPosts.delete(url)
  if (!m) return []
  return [...m.values()].filter(ev => !withdrawn.has(ev.id)).map(ev => Promise.resolve().then(() => relay.publish(ev)).then(() => true, () => false))
}

/**
 * The Relays page's `Sign in now`: sign in to `url` once (asking the bunker, or a signer that was declined before),
 * then re-send the REQs it refused meanwhile. `net` is the pool. -> whether it is signed in.
 */
export async function signInNow(url, net) {
  const key = norm(url)
  if (!signInMode(key)) return false
  declined.delete(key)
  let relay = net.relays.get(key)
  try {
    if (!relay?.connected) relay = await net.ensureRelay(key)
    // This connection already had its one try and it failed: only a fresh connection can try again.
    const t = tries.get(relay)
    if (t?.conn === relay.connectionPromise && !(await t.p)) { net.close([key]); relay = await net.ensureRelay(key) }
  } catch { return false }
  if (!(await signOnce(relay))) return false
  for (const resend of [...(held.get(key) ?? [])]) resend(relay)
  resendHeldReads(key, relay) // the DM reads a bunker account held for it (dm-read-auth.js)
  lastHeldPostSends = resendHeldPosts(key, relay)
  return true
}

let lastHeldPostSends = []
/** Tests: the sends of the held posts the last `Sign in now` made. -> whether each was accepted. */
export const heldPostSends = () => Promise.all(lastHeldPostSends)

/** Tests: forget everything. */
export function resetRelayAuth() {
  setRelayAuth({}); me = ""; leftAccount = false; lists = blankLists(); declined.clear(); held.clear(); heldPosts.clear(); withdrawn.clear(); signerAsks.clear(); lastHeldPostSends = []; groupRelays = { pk: "", urls: new Set() }
}
