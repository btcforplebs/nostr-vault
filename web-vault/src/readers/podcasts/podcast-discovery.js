// Finds podcasts through Nostr alone (Audio plan B5; iPhone PodcastDiscovery.swift, Android PodcastDiscovery.kt): what
// your follows and Hop 2 list, publish and talk about. No directory, no proxy, no fountain.fm page reads (Logen
// 2026-11-25); follows plus Hop 2 through the WoT gate (Logen 2026-12-01). The rules live in
// podcast-discovery-index.js; this only asks relays.
//
// Relays, following the feed's rule (no relay the owner did not pick or a follow did not list, Logen 2026-11-08):
// - follows: your read relays plus each follow's NIP-65 write relays, through the feed's outbox planner (their lists,
//   podcast notes, and the zap receipts that name them as booster with `#P`);
// - Hop 2: your read relays with no author filter, kept only when the gate judges the signer inside or one hop out;
// - NIP-F4 shows someone listed: their own 10154 + 54, from your read relays and their write relays;
// - hosts a show names: their own 10064 + 10164 (podcast-host-claims.js), from your read relays and their write relays.
// The pool checks every signature (pool.js verifyRelayEvent). Results stay in memory; nothing is written.
import { outboxPlan } from "../../net/feed-outbox-plan.js"
import { followOutboxes } from "../../net/relay-suggestions.js"
import { pool, uniq } from "../../net/pool.js"
import { discoveryResult, hostsToCheck, ingest, KIND, LIST_KINDS, newIndex } from "./podcast-discovery-index.js"
import { OWNER_LIST_KINDS } from "./podcast-host-claims.js"
import { BOOST_WINDOW_S } from "./podcast-boosts.js"

/** Authors per filter: relays commonly cap a filter near 1,000 keys. */
export const AUTHOR_CHUNK = 400
const MAX_WAIT_MS = 8000
export const PODCAST_TAG_KINDS = ["podcast:item:guid", "podcast:guid"]

/** The first round of asks: [{ relays, filter }]. `outbox`: outboxPlan's Map url -> [pubkey]. */
export function firstRound(follows, readRelays, outbox, now = Math.floor(Date.now() / 1000)) {
  const jobs = []
  const forAuthors = (authors, relays) => {
    if (!relays.length) return
    for (let i = 0; i < authors.length; i += AUTHOR_CHUNK) {
      const chunk = authors.slice(i, i + AUTHOR_CHUNK)
      jobs.push({ relays, filter: { kinds: LIST_KINDS, authors: chunk, limit: 500 } })
      jobs.push({ relays, filter: { kinds: [KIND.note], authors: chunk, "#k": PODCAST_TAG_KINDS, limit: 500 } })
      // Their boosts: Fountain writes the receipt to the booster's own relays (podcast-boosts.js).
      jobs.push({ relays, filter: { kinds: [KIND.receipt], "#P": chunk, "#k": PODCAST_TAG_KINDS, since: now - BOOST_WINDOW_S, limit: 500 } })
    }
  }
  forAuthors(follows, readRelays)
  for (const [relay, authors] of outbox) forAuthors(authors, [relay])
  // Hop 2: anyone, judged by the gate afterwards.
  if (readRelays.length) {
    jobs.push({ relays: readRelays, filter: { kinds: LIST_KINDS, limit: 300 } })
    jobs.push({ relays: readRelays, filter: { kinds: [KIND.note], "#k": PODCAST_TAG_KINDS, limit: 500 } })
  }
  return jobs
}

/** The asks for NIP-F4 shows people listed but whose episodes didn't come in the first round. */
export function showRound(shows, readRelays, lists) {
  const relays = uniq([...readRelays, ...shows.flatMap(pk => lists.get(pk) ?? [])])
  if (!relays.length || !shows.length) return []
  return [{ relays, filter: { kinds: [KIND.nativeShow, KIND.nativeEpisode], authors: shows.slice(0, AUTHOR_CHUNK), limit: 300 } }]
}

/** The asks for the lists of shows the named hosts say they own (both kinds; the newest wins when read). */
export function hostRound(hosts, readRelays, lists) {
  const relays = uniq([...readRelays, ...hosts.flatMap(pk => lists.get(pk) ?? [])])
  if (!relays.length || !hosts.length) return []
  return [{ relays, filter: { kinds: [...OWNER_LIST_KINDS], authors: hosts.slice(0, AUTHOR_CHUNK), limit: AUTHOR_CHUNK * 2 } }]
}

async function run(jobs, query) {
  const batches = await Promise.all(jobs.map(j => Promise.resolve(query(j.relays, j.filter, { maxWait: MAX_WAIT_MS })).catch(() => [])))
  const seen = new Set()
  return batches.flat().filter(ev => ev?.id && !seen.has(ev.id) && seen.add(ev.id))
}

/** Asks the relays. -> the index (podcast-discovery-index.js); judge it with discoveryResult(index, gate), and again
 *  whenever the gate changes, without asking again. `query`/`fetchLists` are for tests. */
export async function discoverPodcasts({ vault, follows, readRelays, gate, query = (r, f, o) => pool.querySync(r, f, o), fetchLists = followOutboxes }) {
  const authors = uniq(follows)
  const reads = uniq(readRelays)
  const lists = authors.length ? await Promise.resolve(fetchLists({ vault, follows: authors, relays: reads })).catch(() => new Map()) ?? new Map() : new Map()
  const index = ingest(newIndex(), await run(firstRound(authors, reads, outboxPlan(authors, lists, reads)), query))
  const listed = discoveryResult(index, gate).shows.filter(s => !s.episodes.length).map(s => s.pubkey)
  if (listed.length) {
    const showLists = await Promise.resolve(fetchLists({ vault, follows: listed, relays: reads })).catch(() => null) ?? new Map()
    ingest(index, await run(showRound(listed, reads, showLists), query))
  }
  const hosts = hostsToCheck(index)
  if (hosts.length) {
    const hostLists = await Promise.resolve(fetchLists({ vault, follows: hosts, relays: reads })).catch(() => null) ?? new Map()
    ingest(index, await run(hostRound(hosts, reads, hostLists), query))
  }
  return index
}
