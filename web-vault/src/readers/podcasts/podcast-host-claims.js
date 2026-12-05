// Who really hosts a NIP-F4 show (audio hosting plan R0, RESEARCH/NV_AUDIO_HOSTING_F4_2026_12_05.md §5; iPhone
// PodcastHostClaims.swift, Android PodcastHostClaims.kt). Pure, so node tests load it.
//
// A show's 10154 names hosts with `p` tags, but the show key signs that list, so anyone can name anyone. F4 says a host
// "shouldn't be blindly trusted" and must be checked against the host's own list of shows: kind 10064, which the F4
// prose and nips PR 2535 call 10164. Until that settles we read both, and the newest of the two wins.
// - verified host: their newest 10064/10164 lists the show with a `p` tag. Counts toward the WoT ring.
// - claimed host: named by the show, not (or no longer) listed by the host. Shown as "claims host", counts for nothing.
//
// Episodes (kind 54) are regular events, so an edit is a new 54 with the same `i` item guid: readers keep the newest
// per show and guid. A 54 with no guid stands alone.
import { podcastIdsInTags } from "./podcast-id.js"

export const OWNER_LIST_KINDS = Object.freeze([10064, 10164])
export const isOwnerList = kind => OWNER_LIST_KINDS.includes(kind)

const HEX64 = /^[0-9a-f]{64}$/
const lower = s => String(s ?? "").toLowerCase()

/** True when `ev` should replace `old`: newer, or the same second and the lower id (the rule every reader here uses). */
export const isNewer = (ev, old) => !old || ev.created_at > old.created_at || (ev.created_at === old.created_at && ev.id < old.id)

/** Keeps a host's list in `lists` (Map author -> event) when it is the newest of their 10064/10164 seen so far. */
export function keepOwnerList(lists, ev) {
  if (!ev || !isOwnerList(ev.kind) || typeof ev.pubkey !== "string") return lists
  const author = lower(ev.pubkey)
  if (isNewer(ev, lists.get(author))) lists.set(author, ev)
  return lists
}

/** Map author -> newest 10064/10164, from any events. */
export const ownerLists = events => (events ?? []).reduce(keepOwnerList, new Map())

/** The show keys a list names. */
export const listedShows = list => new Set((list?.tags ?? []).filter(t => Array.isArray(t) && t[0] === "p").map(t => lower(t[1])).filter(pk => HEX64.test(pk)))

/** Hosts a 10154 names with `p` tags, each once, in order. */
export function namedHosts(meta) {
  const out = []
  for (const t of meta?.tags ?? []) {
    if (!Array.isArray(t) || t[0] !== "p") continue
    const pk = lower(t[1])
    if (HEX64.test(pk) && !out.includes(pk)) out.push(pk)
  }
  return out
}

/** -> { hosts: [verified pubkey], claimed: [pubkey] } for the show signed by `show`. The show's own key is never its
 *  own host. `lists`: Map author -> newest 10064/10164 (ownerLists). */
export function hostClaims(meta, lists) {
  const show = lower(meta?.pubkey)
  const hosts = [], claimed = []
  for (const pk of namedHosts(meta)) {
    if (pk === show) continue
    if (listedShows(lists?.get(pk)).has(show)) hosts.push(pk)
    else claimed.push(pk)
  }
  return { hosts, claimed }
}

/** The episode's item guid (`i` podcast:item:guid:…), or null. */
export function itemGuid(ev) {
  return podcastIdsInTags(ev?.tags ?? []).find(x => x.id.type === "episode")?.id.guid ?? null
}

/** The key a 54 is kept under: show + item guid when it has one, else its own id. */
export const episodeKey = ev => {
  const guid = itemGuid(ev)
  return guid != null ? `${lower(ev.pubkey)}:guid:${guid}` : `id:${ev.id}`
}

/** Newest 54 per show and item guid, first-seen order of the keys. */
export function newestPerGuid(events) {
  const kept = new Map()
  for (const ev of events ?? []) {
    const k = episodeKey(ev)
    if (isNewer(ev, kept.get(k))) kept.set(k, ev)
  }
  return [...kept.values()]
}

/** The show page's "Hosted by" people in order: verified hosts first, then claims. -> [{ pubkey, claimed }] */
export const hostLine = (hosts = [], claimed = []) => [...hosts.map(pubkey => ({ pubkey, claimed: false })), ...claimed.map(pubkey => ({ pubkey, claimed: true }))]
