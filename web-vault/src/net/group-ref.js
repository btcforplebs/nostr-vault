// Where a NIP-29 group lives, and the group events the app reads (groups rebuild W1,
// RESEARCH/NV_GROUPS_REBUILD_PLAN_2026_12_03.md §3 Web). Pure: no network, so tests and screens can use it.
// Apple twins: Models/Groups/GroupRef.swift, GroupModels.swift, GroupFrames.swift (A1 #2939); the three apps test
// the same fixture (HavenApp/MediaLogicTests/.../Fixtures/Groups/nip29_events.json).
//
// Every way a group reaches the app goes through groupRef / parseGroupRef: a pasted naddr of kind 39000, NIP-29's
// `host'groupid`, a relay and id typed apart, and the `group` tags of a kind 10009. One parser, so one set of
// refusals: a group relay is `wss://` on a public host, never a `.fips` or mesh address (the npub in a .fips name would
// go to DNS), and never this machine (127.0.0.1, localhost, ::1, 0.0.0.0), where a vault may listen.
import { decode } from "nostr-tools/nip19"
import { plainReason } from "./auth-wording.js"
import { meshHost } from "./mesh-host.js"
import { parseDeletion, parseReaction } from "./msg-reactions.js"

export const GROUP_KINDS = Object.freeze({
  chat: 9, reaction: 7, deletion: 5, putUser: 9000, removeUser: 9001, joinRequest: 9021, leaveRequest: 9022,
  simpleGroupsList: 10009, metadata: 39000, admins: 39001, members: 39002, voiceParticipants: 39004,
})

/** Why a reference isn't a group the app will open (GroupRef.ParseError on Apple). */
export const GROUP_REF_ERRORS = Object.freeze({
  notAGroup: "That isn't a group link. Paste a group's naddr, or its host'group-id.",
  noRelay: "That group link doesn't say which relay the group is on.",
  badRelay: "That isn't a relay address.",
  insecureRelay: "Groups need a secure relay (wss://).",
  meshRelay: "Mesh (.fips) relays can't host groups here.",
  loopbackRelay: "That's this computer's own address, not a group relay.",
  badId: "That group id has characters NIP-29 doesn't allow.",
})

/** NIP-29 ids are a-z0-9-_ ; upper case is accepted (some relays use it), nothing that needs escaping. */
export const MAX_GROUP_ID = 128
export const isValidGroupId = id => typeof id === "string" && id.length > 0 && id.length <= MAX_GROUP_ID && /^[A-Za-z0-9_-]+$/.test(id)

/** This machine, however it is spelled: all of 127/8, localhost (and `localhost.`, `*.localhost`), 0.0.0.0, `::`, `::1`
 *  and v4-mapped loopback (`::ffff:7f00:1`, which is how URL writes `::ffff:127.0.0.1`). Tron #2947 LOW 5. */
export function isLoopbackHost(h) {
  const host = String(h ?? "").toLowerCase().replace(/^\[|\]$/g, "").replace(/\.$/, "")
  return /^127\./.test(host) || host === "localhost" || host.endsWith(".localhost") || host === "0.0.0.0" ||
    host === "::" || host === "::1" || /^::ffff:(7f[0-9a-f]{2}:|127\.)/.test(host) || /^0*:0*:0*:0*:0*:0*:0*:0*1$/.test(host)
}
const MESH_SCHEMES = new Set(["fipsmesh:", "nvfips:"])

/**
 * A group relay, normalised (lower-case `wss://host[:port][/path]`, no trailing slash), or { error }.
 * `allowLoopback` lets `ws://` to this machine through, for the local test relay only (never a list from the network:
 * groups.js passes it only in a dev build with the test switch on, Tron #2940).
 */
export function groupRelay(raw, { allowLoopback = false } = {}) {
  const text = String(raw ?? "").trim()
  if (!text || /\s/.test(text)) return { error: "badRelay" }
  let u
  try { u = new URL(text) } catch { return { error: "badRelay" } }
  if (MESH_SCHEMES.has(u.protocol)) return { error: "meshRelay" }
  const host = u.hostname.toLowerCase().replace(/^\[|\]$/g, "")
  if (!host || u.username || u.password || u.search || u.hash) return { error: "badRelay" }
  if (meshHost(text) || /\.fips\.?$/.test(host)) return { error: "meshRelay" }
  const loop = isLoopbackHost(host)
  if (loop && !allowLoopback) return { error: "loopbackRelay" }
  if (u.protocol === "ws:") { if (!(allowLoopback && loop)) return { error: "insecureRelay" } }
  else if (u.protocol !== "wss:") return { error: "badRelay" }
  const path = u.pathname.replace(/\/+$/, "")
  const hostPart = host.includes(":") ? `[${host}]` : host
  return { url: `${u.protocol}//${hostPart}${u.port ? `:${u.port}` : ""}${path}` }
}

/** A relay and id as typed. -> { ref: { relay, id } } or { error } (a GROUP_REF_ERRORS key). */
export function groupRef(relay, id, opts) {
  const gid = String(id ?? "").trim()
  if (!isValidGroupId(gid)) return { error: "badId" }
  const r = groupRelay(relay, opts)
  return r.error ? r : { ref: { relay: r.url, id: gid } }
}

/** A pasted reference: `naddr1…` of kind 39000 (`nostr:` allowed) or `host'groupid` (wss:// assumed). */
export function parseGroupRef(text, opts) {
  let value = String(text ?? "").trim()
  if (/^nostr:/i.test(value)) value = value.slice(6)
  if (/^naddr1/i.test(value)) {
    let d
    try { d = decode(value.toLowerCase()) } catch { return { error: "notAGroup" } }
    if (d.type !== "naddr" || d.data.kind !== GROUP_KINDS.metadata || typeof d.data.identifier !== "string") return { error: "notAGroup" }
    const relay = d.data.relays?.[0]
    if (!relay) return { error: "noRelay" }
    return groupRef(relay, d.data.identifier, opts)
  }
  // A phone's smart punctuation (or a chat app) can turn the ' into ’ ‘ ʼ or `: none of them is ever part of a host or
  // an id, so they read as the '.
  const parts = value.replace(/[\u2018\u2019\u02BC\u0060]/g, "'").split("'")
  if (parts.length !== 2 || !parts[0] || !parts[1]) return { error: "notAGroup" }
  return groupRef(parts[0].includes("://") ? parts[0] : `wss://${parts[0]}`, parts[1], opts)
}

/** One key per group: an id is local to its relay. */
export const groupKey = ref => `${ref.relay}'${ref.id}`
/** The relay's host (and port), for rows and errors. */
export const groupHost = ref => { try { return new URL(ref.relay).host } catch { return ref.relay } }
/** NIP-29's `<host>'<group-id>` for a relay at its host's root; a relay with a path is written whole,
 *  `wss://host/path'<group-id>`, so two groups that differ only by path never show (or share) as the same one
 *  (Apple GroupRef.canonicalId, #3234). parseGroupRef reads both forms back to the same ref. */
export const canonicalId = ref => {
  let path = ""
  try { path = new URL(ref.relay).pathname.replace(/\/+$/, "") } catch {}
  return path ? `${ref.relay}'${ref.id}` : `${groupHost(ref)}'${ref.id}`
}

// ---- Filters and tags ----

/** Chat history and live messages: kind 9 by `#h`. */
export const contentFilter = (ref, { limit = 200, since, until } = {}) =>
  ({ kinds: [GROUP_KINDS.chat], "#h": [ref.id], limit, ...(since != null ? { since } : {}), ...(until != null ? { until } : {}) })
/** Reactions on the chat's messages (kind 7 by `#h`, NIP-25 + NIP-29), apart from the chat's REQ so they never use up
 *  its limit. */
export const reactionFilter = (ref, { limit = 500 } = {}) => ({ kinds: [GROUP_KINDS.reaction, GROUP_KINDS.deletion], "#h": [ref.id], limit })
/** A reaction to group message `m` (Apple GroupFrames.reactionTags): `h`, `e` the message, `p` its author, `k` 9, and a
 *  custom emoji's NIP-30 tag (`custom`: { code, url }). */
export function reactionTags(ref, m, emoji, custom = null) {
  const tags = [["h", ref.id], ["e", m.id], ["p", m.from], ["k", String(GROUP_KINDS.chat)]]
  if (custom?.code && /^https:\/\//i.test(custom.url ?? "") && emoji === `:${custom.code}:`) tags.push(["emoji", custom.code, custom.url])
  return tags
}
/** Taking back reactions `ids` (NIP-09, `h`-tagged for the group). */
export const reactionDeleteTags = (ref, ids) => [["h", ref.id], ...ids.map(id => ["e", id]), ["k", String(GROUP_KINDS.reaction)]]
/** Name, admins, members and who is in the voice room (39004, group audio G5): 39000-39004 carry `d`, not `h` (asking
 *  by `#h` was the Android October bug). Two filters for one REQ: relay29 (gang.nostrvault.app) refuses the whole REQ when
 *  one filter mixes 39000-39002 with any other kind ("blocked: it's not allowed to mix metadata kinds with others",
 *  filter_policy.go), so 39004 asks on its own. */
export const metadataFilters = ref => [
  { kinds: [GROUP_KINDS.metadata, GROUP_KINDS.admins, GROUP_KINDS.members], "#d": [ref.id] },
  { kinds: [GROUP_KINDS.voiceParticipants], "#d": [ref.id] },
]
/** The relay adding (9000) or removing (9001) `member` after a join or leave. */
export const membershipFilter = (ref, member, since) =>
  ({ kinds: [GROUP_KINDS.putUser, GROUP_KINDS.removeUser], "#h": [ref.id], "#p": [String(member).toLowerCase()], since })

export const chatTags = ref => [["h", ref.id]]
export const leaveTags = ref => [["h", ref.id]]
export function joinTags(ref, code) {
  const c = String(code ?? "").trim()
  return c ? [["h", ref.id], ["code", c]] : [["h", ref.id]]
}

// ---- Reading group events ----

const tagValue = (ev, name) => ev?.tags?.find(t => Array.isArray(t) && t.length >= 2 && t[0] === name)?.[1]
const HEX64 = /^[0-9a-f]{64}$/

/** Name, picture, banner and about from a 39000 of this group; null for another group's. */
export function groupInfo(ev, ref) {
  if (ev?.kind !== GROUP_KINDS.metadata || tagValue(ev, "d") !== ref.id) return null
  const name = String(tagValue(ev, "name") ?? "").trim()
  const picture = String(tagValue(ev, "picture") ?? ""), banner = String(tagValue(ev, "banner") ?? "")
  return {
    name: name || ref.id,
    picture: /^https:\/\//i.test(picture) ? picture : "",
    banner: /^https:\/\//i.test(banner) ? banner : "",
    about: String(tagValue(ev, "about") ?? ""),
    isPrivate: ev.tags.some(t => t[0] === "private"),
    isClosed: ev.tags.some(t => t[0] === "closed"),
  }
}

/** `["p", pubkey, role…]` from a 39001 or 39002 of this group: [{ pubkey, roles }], each pubkey once; null otherwise. */
export function groupMembers(ev, ref) {
  if ((ev?.kind !== GROUP_KINDS.admins && ev?.kind !== GROUP_KINDS.members) || tagValue(ev, "d") !== ref.id) return null
  const seen = new Set(), out = []
  for (const t of ev.tags) {
    if (!Array.isArray(t) || t.length < 2 || t[0] !== "p") continue
    const pk = String(t[1]).toLowerCase()
    if (!HEX64.test(pk) || seen.has(pk)) continue
    seen.add(pk)
    out.push({ pubkey: pk, roles: t.slice(2).filter(r => typeof r === "string" && r) })
  }
  return out
}

/** A chat message of this group (kind 9 whose `h` is the id), or null. Threads (11/12) are out of v1. `ps`: the
 *  pubkeys its `p` tags name (the mentions; Mentions only, group-mute.js). */
export function groupMessage(ev, ref, me) {
  if (ev?.kind !== GROUP_KINDS.chat || tagValue(ev, "h") !== ref.id) return null
  // tags ride along: muted hashtags and threads (web-gate.js isMutedNote) and imeta media (group-web-fold.js) read them.
  const tags = Array.isArray(ev.tags) ? ev.tags : []
  const ps = tags.filter(t => Array.isArray(t) && t[0] === "p" && HEX64.test(String(t[1] ?? "").toLowerCase())).map(t => t[1].toLowerCase())
  return { id: ev.id, from: ev.pubkey, text: ev.content, tags, at: ev.created_at, mine: !!me && ev.pubkey === String(me).toLowerCase(), ps }
}

/** A reaction in this group (kind 7 whose `h` is the id) -> { id, from, at, target, emoji, url? } (msg-reactions.js),
 *  or null. */
export function groupReaction(ev, ref) {
  if (ev?.kind !== GROUP_KINDS.reaction || tagValue(ev, "h") !== ref.id || !HEX64.test(ev.pubkey ?? "")) return null
  const r = parseReaction(ev)
  return r && { id: ev.id, from: ev.pubkey, at: ev.created_at, ...r }
}

/** A take-back in this group (kind 5 whose `h` is the id) -> { id, from, ids }, or null. */
export function groupDeletion(ev, ref) {
  if (ev?.kind !== GROUP_KINDS.deletion || tagValue(ev, "h") !== ref.id || !HEX64.test(ev.pubkey ?? "")) return null
  const d = parseDeletion(ev)
  return d && { id: ev.id, from: ev.pubkey, ids: d.ids }
}

/** `messages` (oldest first, by time then id) with `m` in its place; the same array when it was already there. */
export function insertMessage(messages, m) {
  if (messages.some(x => x.id === m.id)) return messages
  const out = messages.slice()
  let i = out.length
  while (i > 0 && (out[i - 1].at > m.at || (out[i - 1].at === m.at && out[i - 1].id > m.id))) i--
  out.splice(i, 0, m)
  return out
}

/** Whether a 9000 adds `member` to this group, or a 39002 lists them. */
export function confirmsMember(ev, ref, member) {
  const me = String(member ?? "").toLowerCase()
  const names = ev?.tags?.some(t => t[0] === "p" && String(t[1]).toLowerCase() === me)
  if (ev?.kind === GROUP_KINDS.putUser) return !!names && tagValue(ev, "h") === ref.id
  if (ev?.kind === GROUP_KINDS.members) return !!names && tagValue(ev, "d") === ref.id
  return false
}

// ---- What the relay's answers mean ----

export const isAuthRequired = message => /^auth-required:/i.test(plainReason(message))
export const isDuplicate = message => /^duplicate:/i.test(String(message ?? ""))

/** The relay's reason as a person reads it: the machine prefix (`restricted:`, `blocked:`…) dropped, a sentence if empty. */
export function relayReason(message) {
  let text = String(message ?? "").trim()
  const m = /^([A-Za-z-]+):\s*/.exec(text)
  if (m) text = text.slice(m[0].length).trim()
  return text ? text[0].toUpperCase() + text.slice(1) : "The relay turned it down."
}
