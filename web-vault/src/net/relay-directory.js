// One address book of relay lists for the whole page (relay loading plan §1, lane W-L; the engine's E1 twin): each
// person's kind 10002 (write and read relays) and kind 10050 (DM inbox), fetched by ONE fetcher and kept in one place.
// It replaces the four caches the screens kept on their own (feed-outbox-plan's localStorage lists, inbox-targets'
// session map, person.js's own 10002 ask, dms.js's 10 min DM lookups).
// Rules (docs/relay-loading/vectors.json "directory", README.md):
// - the newest event per (pubkey, kind) wins; equal created_at: the lowest id (NIP-01 replaceable rule);
// - a list is fresh for 24 h, "no list" for 1 h; a stale entry is still served while it is asked again behind it;
// - an entry not used for 24 h is dropped (Logen 2026-12-11: kept 24 h after last use);
// - asks for missing or stale pubkeys are gathered for 100 ms, then go out as one REQ per 500 sorted authors, for
//   kinds 10002 + 10050, to your read relays plus the two indexers; a pubkey already in flight is not asked again;
// - a list that arrives on any other ask is filed here too (`file`);
// - a message about to be sent uses the 10050 kept here only if it was looked up less than 24 h ago (`forSend`, issue
//   4529). That has its own clock (`dm_checked_at`): only a lookup that asked for the 10050 renews it, never a 10002
//   some other screen filed.
// The engine keeps these in the Vault's /lists (E1); haven.wasm has no such route yet, so the web keeps them in this
// browser (localStorage, one key), which is what feed-outbox-plan.js already did for the Following lists.
import { pool, uniq } from "./pool.js"

export const DIRECTORY_FRESH_MS = 24 * 3600_000
export const DIRECTORY_NONE_FRESH_MS = 3600_000
export const DIRECTORY_KEEP_AFTER_USE_MS = 24 * 3600_000
/** An ask that came back with nothing at all (no list for anyone in it): a failed or stalled ask answers the same,
 *  so it isn't "no list" (Tron, #2773), but it isn't asked again for this long either, so a person tagged in every
 *  post isn't looked up on every send (inbox-targets.js INBOX_MISS_KEEP_MS before the directory). */
export const DIRECTORY_MISS_FRESH_MS = 10 * 60_000
export const DIRECTORY_BATCH_WINDOW_MS = 100
export const DIRECTORY_MAX_AUTHORS = 500
export const DIRECTORY_KINDS = [10002, 10050]
/** The two relays asked for relay lists besides your read relays (the same two in every runtime). */
export const INDEXERS = ["wss://purplepag.es", "wss://user.kindpag.es"]
/** Relays that keep profiles and relay lists, not notes: they never count as somewhere a person posts. */
export const INDEX_ONLY = new Set(["wss://purplepag.es", "wss://user.kindpag.es", "wss://profiles.nostrver.se", "wss://indexer.coracle.social", "wss://directory.yabu.me"])
// Relays kept per list, in this browser. Of the ones someone posts to, enough to get past a run of dead ones at the
// front (2026-12-24: 33 relays listed, the first 9 dead, and none of their posts reached the feed).
const KEEP_PER_LIST = 8
const KEEP_WRITE = 30
const ASK_WAIT_MS = 6000
/** A send waits at most this long for a newer message relay list before it uses the one it has. */
export const DM_CHECK_WAIT_MS = 3000

const IP_LITERAL = /^(\[.*\]|(0x[0-9a-f]+|\d+)(\.(0x[0-9a-f]+|\d+))*)$/i
const PRIVATE_SUFFIX = /\.(localhost|local|onion|fips|internal|lan|home|home\.arpa|corp|intranet|private|test|invalid|arpa)$/

/** One relay however it is spelled, or null when a list must not make this page dial it: only public wss:// by
 *  hostname (no ws://, no IP literal of any form, no dotless name, no localhost, .local, .onion, .fips and other
 *  private-use names, no numeric top-level domain). The engine's outboxRelayKey; vectors "normalize".
 *  -> "wss://host[:port][/path]" or null */
export function relayKey(raw) {
  let u
  try { u = new URL(String(raw ?? "").trim()) } catch { return null }
  if (u.protocol !== "wss:") return null
  const host = u.hostname.toLowerCase().replace(/\.$/, "")
  if (!host.includes(".") || /[:%[\]]/.test(host) || IP_LITERAL.test(host) || host === "localhost" || PRIVATE_SUFFIX.test(host)) return null
  const tld = host.slice(host.lastIndexOf(".") + 1)
  if (!tld || /^\d+$/.test(tld) || tld.startsWith("0x")) return null
  return `wss://${host}${u.port ? `:${u.port}` : ""}${u.pathname.replace(/\/+$/, "")}`
}

const keys = (urls, keep = KEEP_PER_LIST) => uniq((urls ?? []).map(relayKey).filter(Boolean)).slice(0, keep)
const newer = (a, b) => !b || a.created_at > b.created_at || (a.created_at === b.created_at && String(a.id) < String(b.id))

/** The newest 10002 and 10050 per author in `events`. -> Map pubkey -> { 10002?: event, 10050?: event } */
function newestPer(events) {
  const out = new Map()
  for (const ev of events ?? []) {
    if (!ev || !DIRECTORY_KINDS.includes(ev.kind) || typeof ev.pubkey !== "string") continue
    const had = out.get(ev.pubkey) ?? {}
    if (newer(ev, had[ev.kind])) out.set(ev.pubkey, { ...had, [ev.kind]: ev })
  }
  return out
}

/** A kind 10002's relays (NIP-65: an unmarked r tag is both). -> { write: [key], read: [key] } */
export function listOf(ev) {
  const r = (ev?.tags ?? []).filter(t => t?.[0] === "r" && typeof t[1] === "string")
  return { write: keys(r.filter(t => !t[2] || t[2] === "write").map(t => t[1]), KEEP_WRITE), read: keys(r.filter(t => !t[2] || t[2] === "read").map(t => t[1])) }
}
/** A kind 10050's DM inbox relays. -> [key] */
export const dmOf = ev => keys((ev?.tags ?? []).filter(t => t?.[0] === "relay").map(t => t[1]))

/** Each author's lists from `events` (vectors "directory.parse"): `write`/`read` null without a 10002, `dm` null
 *  without a 10050, [] for a list with nothing usable in it (that still counts as a list).
 *  -> Map pubkey -> { write, read, dm, at10002, at10050 } */
export function parseLists(events) {
  const out = new Map()
  for (const [pk, best] of newestPer(events)) {
    const l = best[10002] ? listOf(best[10002]) : { write: null, read: null }
    out.set(pk, { ...l, dm: best[10050] ? dmOf(best[10050]) : null, at10002: best[10002]?.created_at ?? 0, at10050: best[10050]?.created_at ?? 0 })
  }
  return out
}

const FRESH_FOR = { list: DIRECTORY_FRESH_MS, none: DIRECTORY_NONE_FRESH_MS, miss: DIRECTORY_MISS_FRESH_MS }
/** How an entry stands at `now` (vectors "directory.freshness"; "miss" is the web's own). `retryMisses`: a miss
 *  counts as missing (the Following plan asks those again on every load, #2773).
 *  -> "missing" | "evict" | "fresh" | "stale" */
export function freshness(entry, now, { retryMisses = false } = {}) {
  if (!entry) return "missing"
  if (now - entry.last_used > DIRECTORY_KEEP_AFTER_USE_MS) return "evict"
  if (entry.status === "miss" && retryMisses) return "missing"
  return now - entry.fetched_at < (FRESH_FOR[entry.status] ?? DIRECTORY_FRESH_MS) ? "fresh" : entry.status === "miss" ? "missing" : "stale"
}

const STORE_KEY = "nv-relay-directory"
const SAVE_MS = 1000

/**
 * The directory. One per page (`relayDirectory` below); tests make their own with a fake `query`, clock and timer.
 * `ownRead()`: your read relays, asked with the indexers.
 */
export class RelayDirectory {
  #entries = new Map() // pubkey -> { status: "list"|"none"|"miss", write, read, dm, at10002, at10050, fetched_at, last_used, dm_checked_at? }
  #waiting = null // { at, pubkeys: Set, resolve[] } gathered for the next REQ
  #inFlight = new Map() // pubkey -> Promise
  #heard = new Map() // pubkey -> the 10050s an ask still in flight has brought so far
  #saveTimer = null
  constructor({ query = (r, f, o) => pool.querySync(r, f, o), ownRead = () => [], storage = globalThis.localStorage, now = () => Date.now(), timer = (fn, ms) => setTimeout(fn, ms), wait = ASK_WAIT_MS } = {}) {
    Object.assign(this, { query, ownRead, storage, now, timer, wait })
    this.asks = 0 // REQs sent, for tests and the REQ count
    this.#load()
  }

  /** The entry held for `pubkey` (marked used), without asking. -> entry or undefined */
  peek(pubkey) {
    const e = this.#entries.get(pubkey)
    if (e) { e.last_used = this.now(); this.#saveSoon() }
    return e
  }

  /** Lists for `pubkeys`: fresh and stale ones at once (stale ones asked again behind), missing ones asked in the
   *  next batch. -> Promise<Map pubkey -> entry> (only pubkeys with an entry; "none" and "miss" entries included) */
  async get(pubkeys, { retryMisses = false } = {}) {
    const want = uniq(pubkeys ?? []).filter(pk => typeof pk === "string" && pk)
    const now = this.now(), missing = []
    for (const pk of want) {
      const e = this.#entries.get(pk)
      const s = freshness(e, now, { retryMisses })
      if (s === "evict") this.#entries.delete(pk)
      if (s === "missing" || s === "evict") missing.push(pk)
      else if (s === "stale" && !(now - (e.miss_at ?? -Infinity) < DIRECTORY_MISS_FRESH_MS)) this.#ask([pk]).catch(() => {})
      if (e && s !== "evict") e.last_used = now
    }
    if (missing.length) await this.#ask(missing).catch(() => {})
    this.#saveSoon()
    const out = new Map()
    for (const pk of want) { const e = this.#entries.get(pk); if (e) out.set(pk, e) }
    return out
  }

  /** `pubkey`'s entry for a message about to be sent. A 10050 looked up less than 24 h ago is used at once; an older
   *  one, or one never looked up (a list saved before `dm_checked_at`, or an entry made from a 10002 alone), is asked
   *  for first, for at most DM_CHECK_WAIT_MS. `again`: asked for whatever its age (every relay it names failed). What
   *  came in by then counts even while a slow relay holds the ask open; no answer keeps the entry held.
   *  -> entry or undefined */
  async forSend(pubkey, { again = false } = {}) {
    const held = this.#entries.get(pubkey), now = this.now()
    if (held) held.last_used = now // kept through the lookup, however long ago it was used
    const age = now - held?.dm_checked_at
    if (!again && (!held || held.status === "miss" || (age >= 0 && age < DIRECTORY_FRESH_MS))) return (await this.get([pubkey])).get(pubkey)
    await Promise.race([this.#ask([pubkey]).catch(() => {}), new Promise(r => this.timer(r, again ? this.wait : DM_CHECK_WAIT_MS))])
    this.file(this.#heard.get(pubkey))
    return this.peek(pubkey)
  }

  /** File every 10002 / 10050 in `events`, whoever asked for them. A newer list replaces an older one, never the
   *  reverse. Callers only hand in events that came through the pool (verified). */
  file(events, { fetched = this.now() } = {}) {
    let changed = false
    for (const [pk, l] of parseLists(events)) {
      const had = this.#entries.get(pk)
      const next = { status: "none", write: null, read: null, dm: null, at10002: 0, at10050: 0, ...(had?.status === "list" ? had : {}), fetched_at: fetched, last_used: had?.last_used ?? fetched }
      if (l.at10002 && l.at10002 >= (next.at10002 || 0)) Object.assign(next, { write: l.write, read: l.read, at10002: l.at10002, status: "list" })
      if (l.at10050 && l.at10050 >= (next.at10050 || 0)) Object.assign(next, { dm: l.dm, at10050: l.at10050, status: "list" })
      this.#entries.set(pk, next)
      changed = true
    }
    if (changed) this.#saveSoon()
  }

  /** Forget everything held (tests, and an account wipe). */
  clear() { this.#entries.clear(); this.#inFlight.clear(); this.#heard.clear(); try { this.storage?.removeItem(STORE_KEY) } catch {} }

  #ask(pubkeys) {
    const fresh = pubkeys.filter(pk => !this.#inFlight.has(pk))
    const shared = pubkeys.filter(pk => this.#inFlight.has(pk)).map(pk => this.#inFlight.get(pk))
    if (!fresh.length) return Promise.all(shared)
    if (!this.#waiting) {
      const w = (this.#waiting = { pubkeys: new Set() })
      w.done = new Promise(resolve => { w.resolve = resolve })
      this.timer(() => { this.#waiting = null; this.#send([...w.pubkeys]).then(w.resolve, w.resolve) }, DIRECTORY_BATCH_WINDOW_MS)
    }
    const w = this.#waiting
    for (const pk of fresh) { w.pubkeys.add(pk); this.#inFlight.set(pk, w.done) }
    return Promise.all([w.done, ...shared])
  }

  async #send(pubkeys) {
    const relays = uniq([...(this.ownRead() ?? []).map(relayKey).filter(Boolean), ...INDEXERS])
    const sorted = [...pubkeys].sort()
    const jobs = []
    for (let i = 0; i < sorted.length; i += DIRECTORY_MAX_AUTHORS) {
      const authors = sorted.slice(i, i + DIRECTORY_MAX_AUTHORS)
      this.asks++
      // A thrown ask leaves no entry at all; an empty answer leaves a "miss". Every relay gets its full connect: a list
      // on a relay that opened late was taken for "no list" (Tron, PR #1995 review).
      // `first` sees each event as it lands (checked by the pool) and never ends the ask.
      const first = ev => { if (ev?.kind === 10050 && authors.includes(ev.pubkey)) this.#heard.set(ev.pubkey, [...(this.#heard.get(ev.pubkey) ?? []), ev]); return false }
      jobs.push(Promise.resolve(this.query(relays, { kinds: DIRECTORY_KINDS, authors }, { maxWait: this.wait, quickConnect: false, first })).then(evs => {
        const at = this.now()
        const mine = (evs ?? []).filter(e => authors.includes(e?.pubkey))
        this.file(mine, { fetched: at })
        // "No list" only when the ask brought something back: a failed or stalled ask answers [] too (Tron, #2773);
        // those are a "miss", asked again sooner.
        for (const pk of authors) if (!mine.some(e => e.pubkey === pk)) {
          const had = this.#entries.get(pk)
          if (had?.status === "list") { if (mine.length) had.fetched_at = at; else had.miss_at = at }
          else this.#entries.set(pk, { status: mine.length ? "none" : "miss", write: null, read: null, dm: null, at10002: 0, at10050: 0, fetched_at: at, last_used: had?.last_used ?? at })
        }
        // The message relays were looked up: their 10050 came back, or none is held and the ask was answered. A 10050
        // held that no relay sent this time stays, and stays unchecked.
        const dms = new Set(mine.filter(e => e.kind === 10050).map(e => e.pubkey))
        for (const pk of authors) { const e = this.#entries.get(pk); if (e && (dms.has(pk) || (mine.length && !e.dm))) e.dm_checked_at = at }
      }, () => {}).finally(() => { for (const pk of authors) { this.#inFlight.delete(pk); this.#heard.delete(pk) } }))
    }
    await Promise.all(jobs)
    this.#saveSoon()
  }

  #load() {
    try {
      const kept = JSON.parse(this.storage?.getItem(STORE_KEY) ?? "null")
      const now = this.now()
      for (const [pk, e] of Object.entries(kept ?? {})) if (e && typeof e.fetched_at === "number" && freshness(e, now) !== "evict") this.#entries.set(pk, e)
    } catch {}
  }

  #saveSoon() {
    if (this.#saveTimer || !this.storage) return
    this.#saveTimer = this.timer(() => {
      this.#saveTimer = null
      const now = this.now(), out = {}
      for (const [pk, e] of this.#entries) if (freshness(e, now) !== "evict") out[pk] = e
      try { this.storage.setItem(STORE_KEY, JSON.stringify(out)) } catch {}
    }, SAVE_MS)
  }
}

// The page's own directory. Your read relays are set by whoever knows the account (setDirectoryReadRelays).
let readRelays = []
/** Your read relays, asked with the indexers for everyone's lists. `ifNone`: only when none are set yet (a caller that
 *  knows some relays but not that they are yours). */
export const setDirectoryReadRelays = (relays, { ifNone = false } = {}) => { if (!ifNone || !readRelays.length) readRelays = uniq(relays ?? []) }
/** Your read relays as the directory knows them (set by whoever knows the account). */
export const directoryReadRelays = () => readRelays
export const relayDirectory = new RelayDirectory({ ownRead: () => readRelays })
