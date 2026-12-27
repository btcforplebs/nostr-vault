// What each relay is doing right now, for the Relays page (RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md, W-O8): its
// state, since when it has been connected, its last error, how long its last connect took, whether it signed us in
// (NIP-42), and its last LOG_MAX log lines. Kept in memory only: a reload starts it afresh.
//
// Fed by pool.js (connects, closes, NOTICEs, CLOSED reasons, cool-downs), dm-read-auth.js (the sign-ins it makes) and
// list-edit.js (a relay that answered a Save with OK false). Nothing here opens a socket or signs anything.
//
// Screens read it with getRelayStatus / getRelayStatuses and re-read on subscribe(cb), as onAuthProblems
// (dm-read-auth.js). cb is called once per tick however many relays changed in it: a feed load touches dozens.
import { normalizeURL } from "nostr-tools/utils"
import { asksSignIn } from "./auth-wording.js"

/** Log lines kept per relay; the oldest goes first. */
export const LOG_MAX = 100
/** A new line the same as one of the last LOG_FOLD lines folds into it (count up, moved to the end) instead of
 *  adding a line, so a relay going round the same few lines (Connecting, Connect failed, Skipped) keeps one each. */
export const LOG_FOLD = 5
/** Longest text kept from a relay (NOTICE, CLOSED or OK reason): it is the relay's own words, of any length. */
export const TEXT_MAX = 300

/** state: "connecting" | "online" | "offline" (closed or failed) | "cooling" (failed; fresh opens skip it until coolUntil).
 *  signIn: "none" | "asked" (it wants a sign-in) | "signed-in" | "declined" (our signer didn't sign) | "refused" (it turned it down). */
const blank = url => ({ url, state: "offline", since: null, lastError: null, speedMs: null, signIn: "none", coolUntil: null, log: [] })

const book = new Map() // url -> entry, replaced (never changed in place) on every update, so a screen can compare by ===
const listeners = new Set()
let queued = false

const key = url => { try { return normalizeURL(url) } catch { return "" } }
const clip = s => { s = String(s ?? ""); return s.length > TEXT_MAX ? `${s.slice(0, TEXT_MAX)}…` : s }

function notify() {
  if (queued || !listeners.size) return
  queued = true
  queueMicrotask(() => { queued = false; for (const cb of [...listeners]) { try { cb() } catch {} } })
}

/** Lines that differ only in their numbers ("Connected in 80 ms", "skipped for 29 s") count as the same line. */
const sameLine = (a, b) => a.replace(/\d+/g, "#") === b.replace(/\d+/g, "#")

/** `log` with `text` added: a repeat of one of the last LOG_FOLD lines counts that line up and moves it to the end,
 *  with the newest words (their numbers) and time; anything else is a new line. At most LOG_MAX lines. */
export function addLogLine(log, text, now = Date.now()) {
  for (let i = log.length - 1; i >= Math.max(0, log.length - LOG_FOLD); i--) {
    if (sameLine(log[i].text, text)) return [...log.slice(0, i), ...log.slice(i + 1), { at: now, text, n: log[i].n + 1 }]
  }
  return [...log, { at: now, text, n: 1 }].slice(-LOG_MAX)
}

/** Change one relay: `patch` its fields, and add `line` to its log (a repeat of a recent line only counts up). */
function update(url, patch, line) {
  const k = key(url)
  if (!k) return
  const old = book.get(k) ?? blank(k)
  const log = line ? addLogLine(old.log, clip(line)) : old.log
  book.set(k, { ...old, ...patch, log })
  notify()
}

/** One relay's status, or a blank one for a relay not seen yet. */
export const getRelayStatus = url => book.get(key(url)) ?? blank(key(url))
/** Every relay seen so far. */
export const getRelayStatuses = () => [...book.values()]
/** Called after any change (batched per tick). -> unsubscribe */
export function subscribe(cb) { listeners.add(cb); return () => listeners.delete(cb) }
/** Tests: forget everything (listeners stay). */
export function resetRelayStatus() { book.clear() }

/** A socket started to open (a first connect or a reconnect). */
export function relayConnecting(url) {
  if (getRelayStatus(url).state === "connecting") return
  update(url, { state: "connecting" }, "Connecting")
}
/** It opened, after `ms`. Ends a cool-down. */
export function relayConnected(url, ms) {
  const speedMs = Number.isFinite(ms) ? Math.max(0, Math.round(ms)) : null
  update(url, { state: "online", since: Date.now(), speedMs, coolUntil: null }, speedMs == null ? "Connected" : `Connected in ${speedMs} ms`)
}
/** The connection ended: `reason` is nostr-tools' or the pool's; `failed` when it ended in error. A new
 *  connection needs a new sign-in, so a signed-in relay goes back to "none". */
export function relayClosed(url, reason, { failed = false } = {}) {
  const s = getRelayStatus(url)
  const why = clip(reason || "closed")
  const signIn = s.signIn === "signed-in" ? "none" : s.signIn
  update(url, { state: s.state === "cooling" ? "cooling" : "offline", since: null, signIn, ...(failed ? { lastError: why } : {}) }, failed ? `Error: ${why}` : `Closed: ${why}`)
}
/** A connect failed or timed out; fresh opens skip the relay until `until` (pool.js coolDowns). */
export function relayFailed(url, err, until) {
  const why = clip(err?.message ?? err ?? "connect failed")
  update(url, { state: until ? "cooling" : "offline", since: null, lastError: why, coolUntil: until ?? null },
    until ? `Connect failed: ${why} (skipped for ${Math.max(0, Math.round((until - Date.now()) / 1000))} s)` : `Connect failed: ${why}`)
}
/** The pool would not open it: dead host, Never Connect, plain ws://, budget, or still cooling down. Log only. */
export function relaySkipped(url, why) { update(url, {}, `Skipped: ${clip(why)}`) }
/** A NOTICE from the relay. */
export function relayNotice(url, msg) { update(url, {}, `Notice: ${clip(msg)}`) }
/** The relay closed one of our REQs with this reason (CLOSED). auth-required means it asks us to sign in. */
export function relayClosedReq(url, reason) {
  const why = clip(reason)
  const asks = asksSignIn(why) && getRelayStatus(url).signIn === "none"
  update(url, asks ? { signIn: "asked" } : {}, `Request closed: ${why}`)
}
/** The relay didn't take an event: OK false, or the send failed (`what`: what was sent, e.g. "list save"). */
export function relayRejected(url, reason, what = "event") {
  const why = clip(reason)
  update(url, { lastError: why }, `Didn't take ${what}: ${why}`)
}
/** A NIP-42 sign-in step: "asked" | "signed-in" | "declined" | "refused". */
export function relaySignIn(url, signIn, detail) {
  const words = { asked: "Asked to sign in", "signed-in": "Signed in", declined: "Sign-in not signed", refused: "Sign-in refused" }
  update(url, { signIn, ...(signIn === "refused" && detail ? { lastError: clip(detail) } : {}) }, `${words[signIn] ?? signIn}${detail ? `: ${clip(detail)}` : ""}`)
}
