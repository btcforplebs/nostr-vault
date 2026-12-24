// The red ring on the picture of someone who is live right now (NIP-53 kind 30311), as on the iPhone and Android
// (Services/LiveStatusService.swift, Views/Components/LiveAvatarRing.swift). Live now's own home is gone (Logen 12-02):
// the ring is how you see who is on air. Avatars ask by appearing: `watch` collects the keys drawn and, after a short
// pause, one ask goes out for the ones not asked about in the last few minutes, by author and by `p` (zap.stream
// publishes under its own key with the streamer as Host). Nothing is saved: a stream only matters while it runs.
import { LIVE_KIND, STALE_AFTER, isBlockedStream, isPlayableLive, liveRelays, liveStream } from "../readers/live.js"
import { pool } from "./pool.js"

/** RelayRequestBudget.liveRingBatchDelay / liveRingMaxRelays, LiveStatusBook.recheckAfter, maxPerFilter. */
export const BATCH_MS = 3000
export const MAX_RELAYS = 6
export const RECHECK_MS = 3 * 60 * 1000
export const MAX_PER_FILTER = 150
const HEX64 = /^[0-9a-f]{64}$/

/** What has been asked and heard: when each key was last asked, and the newest stream per address. Pure. */
export function createBook() {
  const askedAt = new Map(), streams = new Map()
  return {
    /** Of `keys`, the ones not asked about within RECHECK_MS, marked as asked now. */
    takeDue(keys, now) {
      const due = []
      for (const k of keys) if (!(now - (askedAt.get(k) ?? -Infinity) < RECHECK_MS)) { askedAt.set(k, now); due.push(k) }
      return due
    },
    /** A 30311 heard. -> true when it is new or newer for its address. */
    ingest(ev) {
      const s = liveStream(ev)
      if (!s) return false
      const have = streams.get(s.address)
      if (have && have.createdAt >= s.createdAt) return false
      streams.set(s.address, s)
      return true
    },
    /** host (readers/live-host.js) -> the newest playable, on-air stream they host, blocked hosts and authors left out. */
    live(nowSec, blocked = new Set()) {
      const out = new Map()
      for (const [address, s] of streams) {
        if (nowSec - s.createdAt > STALE_AFTER && !(s.ends && s.ends > nowSec)) { streams.delete(address); continue }
        if (!isPlayableLive(s, nowSec) || isBlockedStream(s, blocked)) continue
        const have = out.get(s.host)
        if (!have || s.createdAt > have.createdAt) out.set(s.host, s)
      }
      return out
    },
    reset() { askedAt.clear(); streams.clear() },
  }
}

/** The asks for `due` keys: by author and by `p`, in chunks a relay takes. */
export function ringFilters(due) {
  const out = []
  for (let i = 0; i < due.length; i += MAX_PER_FILTER) {
    const chunk = due.slice(i, i + MAX_PER_FILTER)
    out.push({ kinds: [LIVE_KIND], authors: chunk, limit: 50 }, { kinds: [LIVE_KIND], "#p": chunk, limit: 50 })
  }
  return out
}

// The page's one ring store. `configure` is called by the app shell with the account's relays and blocks.
const book = createBook()
let config = { account: null, readRelays: [], blocked: new Set(), query: (r, f, o) => pool.querySync(r, f, o) }
let hosts = new Map() // host -> stream
const pending = new Set()
let timer = null
const listeners = new Set()

const republish = () => {
  const next = book.live(Math.floor(Date.now() / 1000), config.blocked)
  const same = next.size === hosts.size && [...next].every(([h, s]) => hosts.get(h)?.id === s.id)
  if (same) return
  hosts = next
  for (const cb of listeners) cb()
}

/** The account in use, its read relays and blocks. A new account forgets every ring. */
export function configureLiveRing({ account, readRelays = [], blocked = new Set(), query } = {}) {
  if (account !== config.account) { book.reset(); if (hosts.size) { hosts = new Map(); for (const cb of listeners) cb() } }
  config = { ...config, account, readRelays, blocked, ...(query ? { query } : {}) }
  republish()
  if (account && pending.size && !timer) timer = setTimeout(flush, BATCH_MS)
}

async function flush() {
  timer = null
  republish() // a stream can end between asks
  // Drawn before the shell said whose account this is (sign-in): keep them for the first ask that can go out.
  const account = config.account
  if (!account) return
  const due = book.takeDue([...pending], Date.now())
  pending.clear()
  if (!due.length) return
  const relays = liveRelays(config.readRelays).slice(0, MAX_RELAYS)
  const evs = (await Promise.all(ringFilters(due).map(f => config.query(relays, f, { maxWait: 10000 }).catch(() => [])))).flat()
  if (account !== config.account) return // switched accounts while it asked: the answer is the old one's
  let changed = false
  for (const ev of evs) if (ev?.kind === LIVE_KIND && book.ingest(ev)) changed = true
  if (changed) republish()
}

/** An avatar for `pubkey` is drawn. */
export function watchLive(pubkey) {
  if (!HEX64.test(pubkey ?? "")) return
  pending.add(pubkey)
  if (!timer) timer = setTimeout(flush, BATCH_MS)
}

/** The stream `pubkey` is hosting right now, or null. */
export const liveStreamOf = pubkey => hosts.get(pubkey) ?? null
/** Calls `cb` when the set of live hosts changes. -> unsubscribe */
export const onLiveRing = cb => { listeners.add(cb); return () => listeners.delete(cb) }

/** Tests: flush now. */
export const flushLiveRing = () => { clearTimeout(timer); return flush() }
