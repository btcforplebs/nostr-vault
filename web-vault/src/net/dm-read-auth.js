// Reading DMs from a relay that wants NIP-42 AUTH before it answers a REQ (a Haven inbox does: only its owner may
// read the wraps addressed to them). The relay closes the REQ with "auth-required: …"; we AUTH as the user and ask
// once more. Every AUTH is signed through dms.js authFor for that relay, so only a bare kind 22242 for one of the
// relays being read is ever signed.
//
// This is done here, per relay, rather than with nostr-tools 2.25.2's `onauth` option, which has three traps:
// - the REQ it re-sends after AUTH isn't kept, so closing the subscription leaves that REQ open (every resync would
//   stack another live DM subscription);
// - a sign function that throws leaves the relay's AUTH promise never settling, so the read never ends and the
//   socket's later AUTHs all wait on it;
// - each subscription on the socket would ask the signer itself.
// So the AUTH is signed here first, and only a signed one is handed to the relay, once per connection and challenge
// (a reconnect is AUTHed again). A relay that then refuses it, or never answers, is dropped so the next look opens a
// fresh socket; the live subscription on that relay was getting nothing from it anyway.
// When the signer doesn't sign (the user declined), that relay isn't asked about again until forgetDeclinedAuth(),
// which the explicit Refresh / Try again call: coming back to the tab must not bring the prompt back.
//
// A bunker (NIP-46) account never signs here by itself (Logen, df3ddfa2): every sign-in is a prompt on the user's
// other device. A read the relay closed with auth-required ends at once as HELD, the relay is marked "asked" and the
// Relays page offers `Sign in now` (relay-auth.js signInNow), which signs in once and hands the connection to
// resendHeldReads: the live subscriptions still open read on it again, and onReadSignedIn's listeners (dms.js) make
// the screens look again, for what the one-shot loads missed.
// A key in the browser or a NIP-07 extension keeps signing by itself.
import { makeAuthEvent } from "nostr-tools/nip42"
import { normalizeURL } from "nostr-tools/utils"
import { asksSignIn } from "./auth-wording.js"
import { isOwnRelay } from "./relay-auth.js"
import { relaySignIn } from "./relay-status.js"

/** How a relay's REQ ends when its AUTH was refused or never answered. */
export const AUTH_FAILED = "auth was required and attempted, but failed"
export const NOT_SIGNED = "auth-required: not signed"
/** How a bunker account's read ends when the relay asked for a sign-in: it waits for `Sign in now`. */
export const HELD = "auth-required: tap Sign in now"
/** A live subscription stops reopening a relay after this many refused AUTHs (each one is a signature). */
export const MAX_REFUSED = 2
/** How long a live subscription waits before opening a relay again, by try. */
export const LIVE_RETRY = [2000, 10_000, 30_000, 60_000]
/** How long an AUTH may take: a bunker signs over its own relay. */
export const AUTH_WAIT = { nip46: 20_000, other: 8000 }

/** A relay that won't serve the legacy messages (kind 4) says so and is done: that is its answer to that ask. Not for a
 *  sign-in, a dropped connection, a later page, or the wraps: those may well be there. */
export const refusedLegacy = (filter, reason) => filter.until === undefined && filter.kinds?.every(k => k === 4) === true && /^(blocked|restricted|unsupported):/.test(reason ?? "")

const norm = u => { try { return normalizeURL(u) } catch { return "" } }
/** With a word of its own before it ("ERROR: auth-required: ..."), only on the account's own relays: no sign-in anywhere new. */
const wantsSignIn = (url, why) => why.startsWith("auth-required") || (asksSignIn(why) && isOwnRelay(url))
const declined = new Set() // relays whose AUTH the signer didn't sign (or left unanswered)

// What the screens say about it: relay -> "declined" (the signer didn't sign) | "refused" (the relay turned the AUTH
// down, or a reader kept being refused). Only the relay's address, never its own words.
const problems = new Map()
const problemListeners = new Set()
export const getAuthProblems = () => [...problems].map(([url, kind]) => ({ url, kind }))
export function onAuthProblems(cb) { problemListeners.add(cb); return () => problemListeners.delete(cb) }
const setProblem = (url, kind) => {
  if (kind ? problems.get(url) === kind : !problems.has(url)) return
  if (kind) problems.set(url, kind); else problems.delete(url)
  for (const cb of problemListeners) cb()
}
// relay -> Set of reopen(relay): live reads waiting for `Sign in now` (bunker accounts).
const held = new Map()
const holdRead = (url, reopen) => {
  if (!held.has(url)) held.set(url, new Set())
  held.get(url).add(reopen)
  return () => held.get(url)?.delete(reopen)
}
const signedInListeners = new Set()
/** `cb([url])` once `Sign in now` signed in to a relay. -> off() */
export function onReadSignedIn(cb) { signedInListeners.add(cb); return () => signedInListeners.delete(cb) }
/** relay-auth.js signInNow: `relay` is signed in now; the reads held for it read again on it. */
export function resendHeldReads(url, relay) {
  const key = norm(url)
  setProblem(key, null)
  for (const reopen of [...(held.get(key) ?? [])]) reopen(relay)
  const urls = [key]
  for (const cb of signedInListeners) { try { cb(urls) } catch {} }
}

/** Refresh / Try again: ask the signer again about relays it didn't sign for, and forget what the screens said. */
export function forgetDeclinedAuth() {
  declined.clear()
  if (problems.size) { problems.clear(); for (const cb of problemListeners) cb() }
}
// relay -> { conn, who, p }: the one AUTH tried on its current connection, in flight or done, shared by every read on
// it. One per connection, whatever the challenge: nostr-tools keeps a connection's first AUTH, so a second one is
// never sent (a relay that hands out a new challenge with every "auth-required" would otherwise be asked, and the
// signer prompted, hundreds of times a second: Tron, #879). A reconnect is a new connection (nostr-tools makes a new
// connectionPromise, and resets its own AUTH state), so it gets its own AUTH.
const authed = new WeakMap()
const sleep = ms => new Promise(r => setTimeout(r, ms))
// A race that doesn't leave its timer running once the work is done.
function within(ms, work) {
  let t
  return Promise.race([work, new Promise((_, reject) => { t = setTimeout(() => reject(new Error("AUTH not answered")), ms) })]).finally(() => clearTimeout(t))
}

// The relay sends its challenge on connect; a CLOSED can beat it by a moment. Wait a little, once per connection:
// a relay that says auth-required and never sends a challenge can't be AUTHed, and every later read on that
// connection learns so at once instead of waiting again.
const challengeWaits = new WeakMap() // relay -> { conn, p }
export const CHALLENGE_WAIT = 300
function challengeOf(relay) {
  if (relay.challenge) return Promise.resolve(relay.challenge)
  const conn = relay.connectionPromise
  const cached = challengeWaits.get(relay)
  if (cached?.conn === conn) return cached.p
  const p = (async () => { for (let i = 0; i * 50 < CHALLENGE_WAIT && !relay.challenge; i++) await sleep(50); return relay.challenge })()
  challengeWaits.set(relay, { conn, p })
  return p
}

/** AUTH this connection once: -> { conn } (the connection it let in) when it's in, or null. A wrapper, because an
 *  async function's result would unwrap the connection's promise. `sign(url, template)` signs, or throws when
 *  the signer won't; `who` is the account signing. `drop(url, relay)` drops a connection that can't be used. */
async function authOnce(relay, url, sign, who, authWait, drop) {
  const challenge = await challengeOf(relay)
  const conn = relay.connectionPromise
  if (!challenge || !conn) return null
  const cached = authed.get(relay)
  if (cached?.conn === conn) {
    if (cached.who === who) return cached.p
    // AUTHed as another account: this connection can't AUTH again, so it goes, and the next look starts afresh.
    try { drop(url, relay) } catch {}
    return null
  }
  const p = (async () => {
    let signed
    // A prompt left open, or a bunker that never answers, counts as declined: quiet until Refresh / Try again.
    relaySignIn(url, "asked", "messages")
    try { signed = await within(authWait, sign(url, makeAuthEvent(relay.url, challenge))) }
    catch { declined.add(url); authed.delete(relay); relaySignIn(url, "declined"); return null } // nothing went to the relay: the connection can still AUTH later
    try { await within(authWait, relay.auth(async () => signed)); relaySignIn(url, "signed-in"); return { conn } }
    catch (err) { relaySignIn(url, "refused", String(err?.message ?? err)); try { drop(url, relay) } catch {} ; return null } // refused or unanswered: that socket keeps the failure
  })()
  authed.set(relay, { conn, who, p })
  return p
}

/**
 * Subscribe across `urls`, answering "auth-required" once per relay. `oneose` once every relay has sent EOSE or
 * closed; `onclose([{ url, reason }])` once every relay has closed. -> { close() }, which closes every REQ, the
 * re-sent ones included.
 */
export function authedSubscribe(net, urls, filter, { onevent, oneose, onclose, maxWait = 8000, sign, who = "", authWait = AUTH_WAIT.other, drop = dropConnection(net), retry, button = false } = {}) {
  const list = [...new Set(urls.map(norm).filter(Boolean))]
  // `answered`: the connection this relay's REQ was AUTHed on. Refused again on it means no further AUTH can help.
  // `tries`: reopenings since the relay last answered; `refusals`: AUTH_FAILED ends, which stop it at MAX_REFUSED.
  const relays = new Map(list.map(url => [url, { sub: null, eosed: false, done: false, reason: "", answered: null, tries: 0, refusals: 0, timer: null, release: null }]))
  const seen = new Set()
  let closed = false, eoseSent = false, closeSent = false
  const check = () => {
    const all = [...relays.values()]
    if (!eoseSent && all.every(r => r.eosed || r.done)) { eoseSent = true; oneose?.() }
    if (!closeSent && all.every(r => r.done)) { closeSent = true; onclose?.(list.map(url => ({ url, reason: relays.get(url).reason }))) }
  }
  const finalEnd = (r, reason) => { if (r.done) return; r.done = true; r.reason = reason; check() }
  // A live subscription (`retry`: the delays) opens a relay again after it ended: dropped by a read whose AUTH failed,
  // closed by the relay, or refused once (a fresh connection may do better). Not after a decline (quiet until Refresh),
  // nor past MAX_REFUSED refusals: each would be another signature.
  const end = (url, r, reason) => {
    if (r.done) return
    if (reason === NOT_SIGNED) setProblem(url, "declined")
    if (reason === AUTH_FAILED) r.refusals++
    const again = retry?.length && !closed && reason !== NOT_SIGNED && r.refusals < MAX_REFUSED
    if (reason === AUTH_FAILED && !again) setProblem(url, "refused")
    if (!again) return finalEnd(r, reason)
    r.timer = setTimeout(() => { r.timer = null; start(url) }, retry[Math.min(r.tries++, retry.length - 1)])
  }
  const open = (url, relay, r) => {
    if (closed) return
    r.eosed = false
    const began = Date.now()
    const sub = relay.subscribe([filter], {
      eoseTimeout: maxWait,
      // Seen only once delivered: the relay asks this before it verifies a copy, so marking here let a forged first
      // copy hide the real event (as pool.js verifiedOnce).
      alreadyHaveEvent: id => seen.has(id),
      onevent: ev => { if (seen.has(ev.id)) return; seen.add(ev.id); onevent?.(ev) },
      // A REQ the relay closed keeps its EOSE timer in nostr-tools: only the current REQ counts.
      oneose: () => { if (r.sub === sub) { r.eosed = true; r.late = Date.now() - began >= maxWait - 5; if (r.answered === relay.connectionPromise) r.tries = 0; check() } },
      onclose: reason => {
        if (r.sub !== sub) return
        r.sub = null
        const why = String(reason ?? "")
        if (closed) return finalEnd(r, why)
        if (!wantsSignIn(url, why)) return end(url, r, why)
        if (declined.has(url)) return end(url, r, NOT_SIGNED)
        if (r.answered && r.answered === relay.connectionPromise) return end(url, r, AUTH_FAILED) // already AUTHed on this connection
        if (button) return hold(url, r)
        authOnce(relay, url, sign, who, authWait, drop).then(ok => {
          if (!ok) return end(url, r, declined.has(url) ? NOT_SIGNED : AUTH_FAILED)
          if (ok.conn === r.answered) return end(url, r, AUTH_FAILED)
          r.answered = ok.conn
          setProblem(url, null)
          open(url, relay, r)
        })
      },
    })
    r.sub = sub
  }
  // A bunker account: nothing is signed here. The read ends now (a one-shot load isn't kept waiting) and, while this
  // subscription is open, reads again on the connection `Sign in now` signed in.
  const hold = (url, r) => {
    relaySignIn(url, "asked", "tap Sign in now")
    setProblem(url, "held")
    r.release?.()
    r.release = holdRead(url, target => {
      r.release?.(); r.release = null
      if (closed) return
      r.done = false; r.reason = ""; r.tries = 0; r.answered = target.connectionPromise
      open(url, target, r)
    })
    finalEnd(r, HELD)
  }
  if (!list.length) queueMicrotask(check)
  function start(url) {
    if (closed) return
    const r = relays.get(url)
    const connect = () => net.ensureRelay(url, { connectionTimeout: maxWait })
    connect().then(async relay => {
      // A connection AUTHed as another account would carry this one's REQs under that identity: start a new one.
      const cached = authed.get(relay)
      if (cached && cached.who !== who && cached.conn === relay.connectionPromise) {
        authed.delete(relay)
        try { drop(url, relay) } catch {}
        relay = await connect()
      }
      // Another read may have just dropped it (as above): use the pool's current connection.
      if (net.relays && net.relays.get(url) !== relay) relay = await connect()
      open(url, relay, r)
    }).catch(err => end(url, r, `connection failure: ${err?.message ?? err}`))
  }
  for (const url of list) start(url)
  return {
    /** Did every relay send its own EOSE, or say it has no legacy messages to give? An EOSE at the time limit is
     *  nostr-tools giving up, not the relay's answer. */
    answered: () => [...relays.values()].every(r => (r.eosed && !r.late) || (!seen.size && refusedLegacy(filter, r.reason))),
    close() {
      closed = true
      for (const r of relays.values()) { clearTimeout(r.timer); r.release?.(); r.release = null; const s = r.sub; r.sub = null; try { s?.close() } catch {} }
    },
  }
}

/** Close the relay's connection, but only if it is still the one that failed (a newer one may have replaced it). */
const dropConnection = net => (url, relay) => { if (!net.relays || net.relays.get(norm(url)) === relay) net.close([url]) }

/** A query that answers AUTH and always ends: the events in by EOSE everywhere, or by the time an AUTH and a full
 *  wait could take. -> events, with `short: true` on them when a relay didn't answer to the end. Rejects when every relay was held for `Sign in now` (a bunker account): nothing was
 *  read, so the caller mustn't count those relays as read. */
export function queryWithAuth(net, urls, filter, { maxWait = 8000, authWait = AUTH_WAIT.other, sign, who, drop = dropConnection(net), button = false } = {}) {
  return new Promise((resolve, reject) => {
    const events = []
    let done = false, sub = null
    // EOSE waits a microtask: when the relays all ended in one go, their closes (and why) come right after it.
    const finish = ends => {
      if (done) return
      done = true; clearTimeout(timer)
      if (!sub?.answered()) events.short = true
      sub?.close()
      if (ends?.length && ends.every(e => e.reason === HELD)) reject(new Error(HELD)); else resolve(events)
    }
    const timer = setTimeout(finish, maxWait + 2 * authWait + 2000) // a sign and an AUTH answer, each up to authWait
    sub = authedSubscribe(net, urls, filter, { maxWait, authWait, sign, who, drop, button, onevent: ev => events.push(ev), oneose: () => queueMicrotask(() => finish()), onclose: finish })
  })
}
