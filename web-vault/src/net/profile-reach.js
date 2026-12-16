// Profile reach (Logen go 7be696c3, plan a3660ae3): a profile change (a new lud16) didn't reach people when its author
// has few relays. Reading: someone's kind 0 is asked for on the relays their 10002 says they write to, the profile
// indexers (PROFILE_INDEXER_RELAYS: purplepag.es and relay.primal.net, nothing else) and our own read relays, and the
// newest copy wins. Before a zap the lightning address is read this way, fresh, not from the copy held. Writing: a saved
// profile is also followed by the user's own 10002 to the indexers, so readers can find their write relays, and the save
// says how many relays took it.
import { verifyEvent } from "nostr-tools/pure"
import { pool, uniq, isLoopback, blockedPlain, DEFAULT_RELAYS, PROFILE_RELAYS, PROFILE_INDEXER_RELAYS } from "./pool.js"
import { relayDirectory, relayKey } from "./relay-directory.js"
import { getProfile, putProfile } from "./profiles.js"
import { storeAll } from "./sync.js"
import { askRelay } from "./follows.js"
import { lookupOwnRelayList } from "./own-relay-refresh.js"

/** How many of someone's write relays are asked: a 10002 can name dozens. */
export const MAX_THEIR_RELAYS = 8
/** How far ahead of this clock a kind 0 may be dated and still count (follows.js MAX_SKEW). */
const MAX_SKEW = 15 * 60
const ASK_MS = 5000
const now = () => Math.floor(Date.now() / 1000)
const verifiedCopy = ({ id, pubkey, created_at, kind, tags, content, sig }) => verifyEvent({ id, pubkey, created_at, kind, tags, content, sig })
const pageProtocol = () => globalThis.location?.protocol

/** A relay URL this page can open: wss, or ws to this machine; never one the browser would block. */
const usable = url => typeof url === "string" && /^wss?:\/\//i.test(url) && !blockedPlain(url, pageProtocol()) && (/^wss:/i.test(url) || isLoopback(url))

/** Their write relays (capped), the profile indexers, our read relays and the defaults: where their newest kind 0 is. */
export function profileReadRelays(theirWrite, ourRead = []) {
  // Someone else's list never points this page at a private host (relayKey: public wss:// only).
  const theirs = uniq((theirWrite ?? []).map(relayKey).filter(Boolean)).slice(0, MAX_THEIR_RELAYS)
  return uniq([...theirs, ...PROFILE_INDEXER_RELAYS, ...(ourRead ?? []), ...DEFAULT_RELAYS, ...PROFILE_RELAYS]).filter(usable)
}

/** Their write relays as their 10002 names them, from the relay directory (asked for when not held). -> [url] */
export async function theirWriteRelays(pubkey, { directory = relayDirectory } = {}) {
  const e = (await directory.get([pubkey]).catch(() => new Map())).get(pubkey)
  return e?.write ?? []
}

/** The newest signed kind 0 by `pubkey` among `evs`, not dated MAX_SKEW or more ahead. */
export function newestProfile(evs, pubkey, at = now()) {
  let best
  for (const ev of evs ?? []) {
    if (ev?.kind !== 0 || ev.pubkey !== pubkey || !(ev.created_at < at + MAX_SKEW)) continue
    if (!best || ev.created_at > best.created_at) best = ev
  }
  return best
}

/**
 * Someone's newest kind 0, asked for now: this browser's copy and every relay profileReadRelays names, each answer
 * signature-checked. A copy newer than the one held goes into the profile cache (the screens redraw) and Haven /feed.
 * -> the newest event, or undefined. `query`, `directory` and `at` are for tests.
 */
export async function freshProfile(ctx, pubkey, { query = (r, f, o) => pool.querySync(r, f, o), directory = relayDirectory, theirWrite, at = now() } = {}) {
  const filter = { kinds: [0], authors: [pubkey] }
  const [local, write] = await Promise.all([
    ctx.vault?.feed?.query(filter).catch(() => []) ?? [],
    theirWrite ? Promise.resolve(theirWrite) : theirWriteRelays(pubkey, { directory }),
  ])
  const relays = profileReadRelays(write, ctx.account?.relays?.read)
  const net = globalThis.navigator?.onLine === false ? [] : await query(relays, filter, { maxWait: ASK_MS }).catch(() => [])
  const signed = (net ?? []).filter(ev => ev?.pubkey === pubkey && verifiedCopy(ev))
  const event = newestProfile([...(local ?? []), ...signed], pubkey, at)
  if (event && putProfile(event) && signed.includes(event) && ctx.vault?.feed) await storeAll(ctx.vault.feed, [event]).catch(() => {})
  return event
}

/** The lightning address (zaps.js lightningOf) from someone's newest kind 0, asked for fresh. Falls back to the copy
 *  held when no relay answers. `lightningOf` is passed in so this file doesn't import zaps.js. */
export async function freshLightningAddress(ctx, pubkey, lightningOf, opts) {
  const ev = await freshProfile(ctx, pubkey, opts).catch(() => undefined)
  let content = null
  try { content = JSON.parse(ev?.content ?? "null") } catch {}
  return lightningOf(content ?? getProfile(pubkey))
}

/**
 * The user's own newest 10002 sent, as it is (already signed), to the profile indexers, so someone reading a profile
 * finds the relays it is written to. Nothing is signed here. -> [{ url, ok }] or [] when no list is known.
 * `lookup` and `publish` are for tests.
 */
export async function shareRelayList(ctx, { lookup = lookupOwnRelayList, publish = (urls, ev) => pool.publish(urls, ev) } = {}) {
  const pubkey = ctx.session.pubkey
  const { event } = await lookup({ vault: ctx.vault, pubkey, relays: ctx.account?.relays?.write ?? [], ask: askRelay })
  if (event?.kind !== 10002 || event.pubkey !== pubkey) return []
  const urls = PROFILE_INDEXER_RELAYS
  const results = await Promise.allSettled(publish(urls, event))
  return results.map((r, i) => ({ url: urls[i], ok: r.status === "fulfilled" }))
}

const INDEXER_NAMES = { "wss://purplepag.es": "purplepag.es", "wss://relay.primal.net": "Primal" }
/** Fewer relays than this taking a profile and the save warns. */
export const MIN_TAKEN = 2

/**
 * What the screen says once every relay answered a profile save (saveProfile's `settled`):
 * "Saved to 4 relays, including purplepag.es and Primal", and a warning when fewer than MIN_TAKEN took it.
 * -> { message, warn }
 */
export function saveSummary(results) {
  const took = (results ?? []).filter(r => r.ok)
  const n = took.length
  const names = PROFILE_INDEXER_RELAYS.filter(u => took.some(r => relayKey(r.url) === u || r.url === u)).map(u => INDEXER_NAMES[u] ?? u)
  const relays = `${n} relay${n === 1 ? "" : "s"}`
  const including = names.length ? `, including ${names.join(" and ")}` : ""
  if (n < MIN_TAKEN) return { warn: true, message: `Saved to only ${relays}${including}. People on other relays may still see your old profile.` }
  return { warn: false, message: `Saved to ${relays}${including}` }
}

/** A 10002's relays in its order, each with what it is for (NIP-65: an unmarked r tag is both). -> [{ url, read, write }] */
export function relayRows(ev) {
  const rows = new Map()
  for (const t of ev?.tags ?? []) {
    if (t?.[0] !== "r" || typeof t[1] !== "string" || !/^wss?:\/\//i.test(t[1].trim())) continue
    const url = t[1].trim().replace(/\/+$/, "")
    const row = rows.get(url) ?? { url, read: false, write: false }
    if (t[2] !== "write") row.read = true
    if (t[2] !== "read") row.write = true
    rows.set(url, row)
  }
  // Where they publish first: the rows people come here for.
  return [...rows.values()].sort((a, b) => Number(b.write) - Number(a.write))
}

/**
 * Someone's relay list (their newest signed 10002), asked for now on the profile indexers, the defaults, our read
 * relays and the write relays the directory already holds for them. Filed in the relay directory for every other screen.
 * -> { event, rows } (event undefined: they have none, as far as these relays know). `query` and `directory` are for tests.
 */
export async function theirRelayList(ctx, pubkey, { query = (r, f, o) => pool.querySync(r, f, o), directory = relayDirectory, at = now() } = {}) {
  const held = directory.peek(pubkey)?.write ?? []
  const relays = profileReadRelays(held, ctx.account?.relays?.read)
  const evs = await query(relays, { kinds: [10002], authors: [pubkey] }, { maxWait: ASK_MS, quickConnect: false })
  let event
  for (const ev of evs ?? []) {
    if (ev?.kind !== 10002 || ev.pubkey !== pubkey || !(ev.created_at < at + MAX_SKEW) || !verifiedCopy(ev)) continue
    if (!event || ev.created_at > event.created_at) event = ev
  }
  if (event) directory.file([event])
  return { event, rows: relayRows(event) }
}
