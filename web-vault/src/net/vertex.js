// Vertex's Verify Reputation service (vertexlab.io), the follower count npub.world shows, as the iPhone's
// VertexReputation.swift and NostrService.fetchVertexFollowerCount: a signed kind 5312 naming the profile goes to
// Vertex's relay, and Vertex answers with a kind 6312 whose first entry is that profile, or a kind 7000 error (a key
// with no credits). https://vertexlab.io/docs/endpoints/verify-reputation/
//
// Off until turned on in Settings › Privacy (this device only, never published), and asked only with a key kept in
// this browser: an extension or a bunker would be asked to sign for every profile opened. The request is signed by
// your key and names the profile, so Vertex learns whose profiles you open (the setting's info says so).
import { verifyEvent } from "nostr-tools/pure"
import { pool } from "./pool.js"

export const VERTEX_RELAY = "wss://relay.vertexlab.io"
/** The key Vertex signs its answers with. Anything else on its relay tagging our request is ignored. */
export const VERTEX_PUBKEY = "b0565a0d950477811f35ff76e5981ede67a90469a97feec13dc17f36290debfe"
export const REQUEST_KIND = 5312
export const RESULT_KIND = 6312
export const FEEDBACK_KIND = 7000
const ASK_MS = 6000
/** As the iPhone's VertexReputation.Cache: answers kept half an hour, and half an hour's pause after a refusal. */
export const ANSWER_MS = 30 * 60 * 1000
export const REFUSAL_PAUSE_MS = 30 * 60 * 1000
/** How many of the profile's top followers (by Vertex rank) one answer lists after the profile itself: Vertex's most
 *  (Tal 2026-12-02, 839bb3b9). The profile popup's Followers tab shows them as "Showing 100 of M". */
export const TOP_LIMIT = 100

// ---- the setting (Settings › Privacy › Follower Counts from Vertex) ----

const KEY = "nv-vertex-lookups"
let on = null // cached setting; null = read it again

/** Off unless turned on, as on Apple and Android. */
export function vertexLookups(storage = globalThis.localStorage) {
  if (on !== null && storage === globalThis.localStorage) return on
  let v = false
  try { v = storage?.getItem(KEY) === "1" } catch {}
  if (storage === globalThis.localStorage) on = v
  return v
}
export function setVertexLookups(value, storage = globalThis.localStorage) {
  try { if (value) storage?.setItem(KEY, "1"); else storage?.removeItem(KEY) } catch {}
  on = null
  return vertexLookups(storage)
}
// Another tab changed it.
globalThis.addEventListener?.("storage", e => { if (e.key === KEY || e.key === null) on = null })

// ---- one answer ----

export const requestTemplate = (target, now = Date.now) => ({ kind: REQUEST_KIND, created_at: Math.floor(now() / 1000), content: "", tags: [["param", "target", target], ["param", "limit", String(TOP_LIMIT)]] })

/**
 * Reads one event from Vertex's relay (VertexReputation.reply). -> { followers, follows, top } | { failed } | null when it isn't
 * the answer to `requestId` (wrong author, wrong request, or a non-final status), so keep waiting.
 */
export function vertexReply(ev, requestId, target) {
  if (ev?.pubkey !== VERTEX_PUBKEY || !ev.tags?.some(t => t.length >= 2 && t[0] === "e" && t[1] === requestId)) return null
  if (ev.kind === RESULT_KIND) {
    let rows = []
    try { rows = JSON.parse(ev.content) } catch {}
    const first = Array.isArray(rows) ? rows[0] : null
    const n = first?.followers
    if (first?.pubkey !== target || !Number.isInteger(n) || n < 0) return { failed: "unreadable result" }
    // `follows`: how many the profile follows (Tao 2026-12-02); `top`: the entries after it, its top followers by rank.
    const follows = Number.isInteger(first.follows) && first.follows >= 0 ? first.follows : null
    const top = [...new Set(rows.slice(1).map(r => r?.pubkey).filter(k => typeof k === "string" && /^[0-9a-f]{64}$/.test(k) && k !== target))].slice(0, TOP_LIMIT)
    return { followers: n, follows, top }
  }
  if (ev.kind === FEEDBACK_KIND) {
    const status = ev.tags.find(t => t.length >= 2 && t[0] === "status")
    return status?.[1] === "error" ? { failed: status[2] ?? "error" } : null
  }
  return null
}

// ---- kept answers ----

const answers = new Map() // target -> { count, follows, top, at }
let refusedAt = null

/** A kept Vertex count for target, or undefined. */
export function keptVertex(target, now = Date.now()) {
  const hit = answers.get(target)
  return hit && now - hit.at < ANSWER_MS ? hit.count : undefined
}
const shouldAsk = now => refusedAt == null || now - refusedAt >= REFUSAL_PAUSE_MS
function record(reply, target, now) {
  if ("followers" in reply) { answers.set(target, { count: reply.followers, follows: reply.follows ?? null, top: reply.top ?? [], at: now }); refusedAt = null } else refusedAt = now
}
/** The whole kept answer for target: { followers, follows (null when Vertex left it out), top: [pubkey] }, or undefined. */
export function keptVertexAnswer(target, now = Date.now()) {
  const hit = answers.get(target)
  return hit && now - hit.at < ANSWER_MS ? { followers: hit.count, follows: hit.follows, top: hit.top } : undefined
}
/** For tests: forget every kept answer and refusal. */
export function forgetVertex() { answers.clear(); refusedAt = null }

/** verifyEvent on a fresh copy: it trusts a "verified" flag an event object carries (blocks.js does the same). */
const verified = ({ id, pubkey, created_at, kind, tags, content, sig }) => { try { return verifyEvent({ id, pubkey, created_at, kind, tags, content, sig }) } catch { return false } }

/**
 * target's follower count from Vertex, or null when Vertex isn't asked or can't answer: the setting is off (the
 * default), the key isn't kept in this browser (`signer.method` is not "local"), Vertex refused within the last half
 * hour, or no answer came in `ms`. Only a reply is kept: no answer in time says nothing about credits.
 */
export async function fetchVertexFollowers(target, signer, { enabled = vertexLookups, ensure = u => pool.ensureRelay(u), verify = verified, ms = ASK_MS, now = Date.now } = {}) {
  const kept = keptVertex(target, now())
  if (kept != null) return kept
  if (!enabled() || signer?.method !== "local" || signer.readOnly || !shouldAsk(now())) return null
  let request, relay
  try {
    const template = requestTemplate(target, now)
    request = await signer.signEvent(template)
    if (request?.kind !== REQUEST_KIND || request.content !== "" || JSON.stringify(request.tags) !== JSON.stringify(template.tags)) return null
    relay = await ensure(VERTEX_RELAY)
  } catch { return null }
  let sub, timer
  const reply = await new Promise(resolve => {
    timer = setTimeout(() => resolve(null), ms)
    try {
      // Listen first, so a fast answer isn't missed.
      sub = relay.subscribe([{ kinds: [RESULT_KIND, FEEDBACK_KIND], "#e": [request.id] }], {
        onevent: ev => { const r = verify(ev) ? vertexReply(ev, request.id, target) : null; if (r) resolve(r) },
      })
      Promise.resolve(relay.publish(request)).catch(() => {})
    } catch { resolve(null) }
  })
  clearTimeout(timer)
  try { sub?.close() } catch {}
  if (!reply) return null
  record(reply, target, now())
  return "followers" in reply ? reply.followers : null
}
