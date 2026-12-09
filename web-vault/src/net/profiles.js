// Names and pictures of the people in the feed (kind 0). Haven /feed keeps them (owner streams may cache kind 0
// there), so they're there offline; this module holds the ones in use in memory and tells the screens.
import { pool, PROFILE_RELAYS, uniq } from "./pool.js"
import { storeAll } from "./sync.js"
import { emojiMap } from "./custom-emoji.js"
import { notePublicKeys } from "./secret-key-leak.js"

const cache = new Map()
const listeners = new Set()
// pubkey -> the fetch asking for it now: a second ask waits on that one instead of asking again.
const inflight = new Map()

// M1 kept them in localStorage; Haven has them now.
globalThis.localStorage?.removeItem("nv-profiles")

export const getProfile = pk => cache.get(pk)
export function onProfiles(cb) { listeners.add(cb); return () => listeners.delete(cb) }

/** Store one kind 0 and tell the screens (main.jsx's own-profile path). Batches use store() + one changed(). */
export function putProfile(ev) {
  const stored = store(ev)
  if (stored) changed()
  return stored
}

function store(ev) {
  // Safe only because this event came through pool.js (nostr-tools SimplePool passes verifyEvent).
  // If you ever call this with an event from another source, check `signed` first — `lud16`/`lud06` decide who the Zap button pays.
  if (ev?.kind !== 0) return false
  // A profile that publishes a secret key: that key's own account is marked public (net/secret-key-leak.js), even
  // when this copy is older than the one kept.
  notePublicKeys(ev)
  const have = cache.get(ev.pubkey)
  if (have && have.created_at >= ev.created_at) return false
  let c
  try { c = JSON.parse(ev.content) } catch { return false }
  cache.set(ev.pubkey, { name: str(c.display_name) || str(c.name), picture: str(c.picture), about: str(c.about), banner: str(c.banner), nip05: str(c.nip05), lud16: str(c.lud16), lud06: str(c.lud06), website: link(c.website), created_at: ev.created_at, ...emojiOf(ev) })
  return true
}

/** NIP-30: the kind 0's emoji tags, for :shortcode: in the name (CustomEmoji.jsx). Left off when there are none. */
const emojiOf = ev => { const m = emojiMap(ev.tags); return m.size ? { emoji: m } : {} }

function changed() { for (const cb of listeners) cb() }

/**
 * Load kind 0 for any of these pubkeys not in memory yet: from Haven /feed first, then the network for the rest
 * (or all of them, with force), writing what the network returns into Haven. `save: false` keeps what the network
 * returns in memory only (strangers on the Global and Hashtag feeds). Each relay's answer is drawn as it lands and
 * written in one batch, not one event at a time after the slowest relay. Pubkeys another call is fetching right
 * now are waited on, not asked again. `query` is for tests. `everyRelay` asks the index and the account's relays at once
 * instead of the index first: for one profile being opened, where an index relay that hangs held its name for
 * INDEX_WAIT_MS (profile-load audit 2026-12-07 #4) and the extra copies cost next to nothing.
 */
export async function fetchProfiles(vault, pubkeys, relays, { force = false, save = true, everyRelay = false, query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const all = uniq(pubkeys)
  const waits = uniq(all.filter(pk => inflight.has(pk)).map(pk => inflight.get(pk)))
  const want = all.filter(pk => (force || !cache.has(pk)) && !inflight.has(pk))
  const work = want.length ? load(vault, want, relays, { force, save, everyRelay, query }) : null
  if (work) want.forEach(pk => inflight.set(pk, work))
  try {
    await Promise.all([work, ...waits].filter(Boolean).map(p => p.catch(() => {})))
    await work
  } finally {
    if (work) want.forEach(pk => { if (inflight.get(pk) === work) inflight.delete(pk) })
  }
}

// Network asks in flight at once, per relay: a relay answers several, but 8 chunks of 200 one after another each
// waited on the slowest relay (6 s), and a big Followers list never finished naming.
const WAVE = 3
// How long the index relays (PROFILE_RELAYS) get before the account's own relays are asked for whoever they haven't
// named (LAUNCH-6b). The first-minute rig's index relays answer in under 0.7 s.
export const INDEX_WAIT_MS = 1500

async function load(vault, want, relays, { force, save, everyRelay, query }) {
  // The index relays first, the account's own relays then only for whoever they had no profile for (LAUNCH-6b): each
  // chunk went to all six, and the same ~170 profiles came down three times in the signed-in first minute
  // (RESEARCH/NV_LAUNCH6_WEB_FIRST_MINUTE_2026_12_05.md). force (a profile opened, Refresh) still asks every relay: it
  // is there for the newest copy, which may be on one relay only.
  const index = PROFILE_RELAYS, own = uniq(relays).filter(u => !index.includes(u))
  const chunks = []
  for (let i = 0; i < want.length; i += 200) chunks.push(want.slice(i, i + 200))
  // Haven first, for every chunk: a local read takes milliseconds, a relay's answer seconds.
  for (const chunk of chunks) {
    const local = await vault.feed.query({ kinds: [0], authors: chunk })
    if (local.map(store).some(Boolean)) changed()
  }
  if (globalThis.navigator?.onLine === false) return
  const from = (urls, authors) => Promise.all(urls.map(async url => {
    const evs = await query([url], { kinds: [0], authors }, { maxWait: 6000 }).catch(() => [])
    // Only what is newer than what is held: the same kind 0 from a second relay isn't drawn or written again.
    const fresh = evs.filter(store)
    if (!fresh.length) return
    changed()
    if (save) await storeAll(vault.feed, fresh)
  }))
  const ask = async chunk => {
    const missing = force ? chunk : chunk.filter(pk => !cache.has(pk))
    if (!missing.length) return
    if (force || everyRelay) return from(uniq([...own, ...index]), missing)
    // An index relay that hangs (up to maxWait) doesn't hold the rest back: the own relays are asked at INDEX_WAIT_MS
    // at the latest, for whoever is still unnamed then.
    const first = from(index, missing)
    await Promise.race([first, new Promise(r => setTimeout(r, INDEX_WAIT_MS))])
    const still = missing.filter(pk => !cache.has(pk))
    await Promise.all([first, still.length ? from(own, still) : null])
  }
  for (let i = 0; i < chunks.length; i += WAVE) await Promise.all(chunks.slice(i, i + WAVE).map(ask))
}

/** Resolves once every one of `pubkeys` has a name in memory, or `work` (the fetch for them) has settled. */
export function namesIn(pubkeys, work) {
  const named = () => pubkeys.every(pk => cache.has(pk))
  if (named()) return Promise.resolve()
  return new Promise(resolve => {
    const done = () => { off(); resolve() }
    const off = onProfiles(() => { if (named()) done() })
    Promise.resolve(work).then(done, done)
  })
}

const str = v => (typeof v === "string" ? v.trim() : "")

// A profile's website, only ever as an http(s) URL: a bare "example.com" gets https://, any other scheme
// (javascript:, data:, nostr:) is dropped, so the chip's href can't run anything.
export function link(v) {
  const s = str(v)
  if (!s) return ""
  try {
    const u = new URL(/^[a-z][a-z0-9+.-]*:/i.test(s) ? s : `https://${s}`)
    return u.protocol === "http:" || u.protocol === "https:" ? u.href : ""
  } catch { return "" }
}
