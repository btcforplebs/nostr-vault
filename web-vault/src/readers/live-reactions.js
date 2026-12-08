// Emoji reactions on a livestream (voice room plan §5b): public kind 7 on the stream's address, the NIP-25 a/p/k shape
// zap.stream counts and Nests-style clients float. Read with a filter of its own, never mixed into the chat's REQ, so a
// burst of hearts can't push chat lines out of its limit. The burst rules are net/reaction-burst.js. A stream is
// public already: a kind 7 says you were watching, as a 1311 line does.
import { LIVE_KIND, STREAM_RELAY } from "./live.js"
import { signed } from "./live-chat.js"
import { oneEmoji, REACTIONS } from "../net/reaction-burst.js"

export const REACTION_KIND = 7
/** How far back the reaction filter starts, and how far from now a reaction's time may be, in seconds. */
export const REACTION_SLACK_S = 60
/** The most the first answer brings back: only the last 10 s ever float, so a minute of thousands is wasted work. */
export const REACTION_LIMIT = 50

/** The stream's reactions from `since` (seconds), on the chat's relays, newest 50 at most. */
export const reactionFilter = (s, since) => ({ kinds: [REACTION_KIND], "#a": [s.address], since, limit: REACTION_LIMIT })

/**
 * A reaction from a relay event, or null: not kind 7, not signed by who it says, not for this stream (its exact `a`),
 * not exactly one emoji, more than 60 s from `now` (seconds), older than 10 s (not yours: it would never float), or from someone in `hidden` (blocked or muted).
 * -> { id, from, emoji, at: ms, mine }
 */
export function reactionRow(ev, address, { now = Math.floor(Date.now() / 1000), hidden = new Set(), me = null } = {}) {
  if (ev?.kind !== REACTION_KIND || !ev.id) return null
  if (!(ev.tags ?? []).some(t => Array.isArray(t) && t[0] === "a" && t[1] === address)) return null
  if (Math.abs(now - (ev.created_at ?? 0)) > REACTION_SLACK_S) return null
  const mine = !!me && ev.pubkey === me
  if (!mine && now - ev.created_at > REACTIONS.backlogMs / 1000) return null // would never float: skip the signature check
  const emoji = oneEmoji(ev.content)
  if (!emoji || hidden.has(ev.pubkey) || !signed(ev)) return null
  return { id: ev.id, from: ev.pubkey, emoji, at: ev.created_at * 1000, mine }
}

/** The kind 7 a reaction is sent as: plain signed, no proof of work (a 2 s mine per tap kills a quick reaction). */
export const reactionTemplate = (s, emoji, now = Math.floor(Date.now() / 1000)) => ({
  kind: REACTION_KIND, created_at: now, content: emoji,
  tags: [["a", s.address, STREAM_RELAY], ...(s.host ? [["p", s.host]] : []), ["k", String(LIVE_KIND)]],
})

/**
 * The stream's reactions, live: a subscription from a minute ago that a hidden page lets go of (as the chat's,
 * live-chat-feed.js); shown again, it opens from now, since old reactions never float. -> close(). `doc`/`now` for tests.
 */
export function openReactionFeed({ pool, relays, stream, onEvent, doc = globalThis.document, now = () => Math.floor(Date.now() / 1000) }) {
  let sub = null, live = true
  const open = since => { sub = pool.subscribeMany(relays, reactionFilter(stream, since), { onevent: ev => { if (live) onEvent(ev) } }) }
  const visibility = () => {
    if (!live) return
    if (doc?.visibilityState === "hidden") { sub?.close(); sub = null }
    else if (!sub) open(now())
  }
  if (doc?.visibilityState !== "hidden") open(now() - REACTION_SLACK_S)
  doc?.addEventListener?.("visibilitychange", visibility)
  return () => { live = false; sub?.close(); sub = null; doc?.removeEventListener?.("visibilitychange", visibility) }
}
