// How a group is shared and opened (one-tap join, RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md §2 "The shared link"; same
// format as Android, Ted in nv-web 12-04). Pure: no network, so tests and screens can use it.
//
// - The link: https://nostrvault.app/g/<naddr1…>[?code=<code>]. The naddr is kind 39000, d = the group id, one relay
//   = the group relay, author = the relay's NIP-11 key. With no known key the path is `host'id` percent-encoded
//   instead: nostr-tools (and most JS clients) refuse an naddr without an author ("missing TLV 2 for naddr").
// - The app link: nostrvault://group?ref=<naddr or host'id>[&code=<code>].
// - The share text, one item per line: "Join <name> in Nostr Vault:", the https link, the app link, `host'id` (the
//   whole relay URL'id when the relay has a path), and
//   "Invite code: <code>" when there is one. Any line of it pastes into Join a group.
import { naddrEncode } from "nostr-tools/nip19"
import { GROUP_KINDS, canonicalId, groupKey, parseGroupRef } from "./group-ref.js"

export const GROUP_SITE = "https://nostrvault.app"
const HEX64 = /^[0-9a-f]{64}$/
/** encodeURIComponent leaves `'` as it is; chat apps' link finders can end a link there, so it goes as %27. */
const enc = s => encodeURIComponent(s).replace(/'/g, "%27")

/** kind 39000's naddr for `ref`, or "" when the relay's key isn't known. */
export function groupNaddr(ref, relayPk) {
  const pk = String(relayPk ?? "").toLowerCase()
  if (!HEX64.test(pk)) return ""
  return naddrEncode({ kind: GROUP_KINDS.metadata, pubkey: pk, identifier: ref.id, relays: [ref.relay] })
}

/** The group by name alone: NIP-29's `host'id` for a relay at its host's root, the whole `wss://host/path'id` for one
 *  with a path (`host'id` would name a different relay: the one at the root). Both paste into Join a group. */
export function groupShareId(ref) {
  let path = ""
  try { path = new URL(ref.relay).pathname.replace(/\/+$/, "") } catch {}
  return path ? `${ref.relay}'${ref.id}` : canonicalId(ref)
}

/** What the link and the app link carry for the group: the naddr, else groupShareId. */
const groupToken = (ref, relayPk) => groupNaddr(ref, relayPk) || groupShareId(ref)
const withCode = code => (String(code ?? "").trim() ? `code=${enc(String(code).trim())}` : "")

/** https://nostrvault.app/g/<naddr | host'id>[?code=] */
export function groupShareUrl(ref, relayPk, code) {
  const c = withCode(code)
  return `${GROUP_SITE}/g/${enc(groupToken(ref, relayPk))}${c ? `?${c}` : ""}`
}

/** nostrvault://group?ref=<naddr | host'id>[&code=] */
export function groupAppLink(ref, relayPk, code) {
  const c = withCode(code)
  return `nostrvault://group?ref=${enc(groupToken(ref, relayPk))}${c ? `&${c}` : ""}`
}

/** The text Share group (any member) and Share invite (an admin, with `code`) send. */
export function groupShareText(name, ref, relayPk, code) {
  const lines = [`Join ${name || ref.id} in Nostr Vault:`, groupShareUrl(ref, relayPk, code), groupAppLink(ref, relayPk, code), groupShareId(ref)]
  if (String(code ?? "").trim()) lines.push(`Invite code: ${String(code).trim()}`)
  return lines.join("\n")
}

/** The web app's own address for the group (net GroupsSection groupHash), with the invite code riding along. */
export const groupPageHash = (ref, code) => `#/group/${encodeURIComponent(groupKey(ref))}${withCode(code) ? `?${withCode(code)}` : ""}`

function oneLine(line, opts) {
  const s = line.trim().replace(/^<|>$/g, "")
  if (!s) return null
  // https://nostrvault.app/g/<token>[?code=] (any host: a copy of the page from another domain reads the same)
  let m = /^https?:\/\/[^/\s]+\/g\/([^?#\s]+)(?:\?(\S*))?$/i.exec(s)
  if (m) {
    let token
    try { token = decodeURIComponent(m[1]) } catch { return null }
    const r = parseGroupRef(token, opts)
    return r.ref ? { ref: r.ref, code: new URLSearchParams(m[2] ?? "").get("code") ?? "" } : null
  }
  m = /^nostrvault:\/\/group\?(\S+)$/i.exec(s)
  if (m) {
    const q = new URLSearchParams(m[1])
    const r = parseGroupRef(q.get("ref") ?? "", opts)
    return r.ref ? { ref: r.ref, code: q.get("code") ?? "" } : null
  }
  const r = parseGroupRef(s, opts)
  return r.ref ? { ref: r.ref, code: "" } : null
}

/**
 * Anything someone pastes or opens for a group: the /g/ link, the app link, an naddr (nostr: allowed), `host'id`, or
 * the whole share text (its first line that names a group, plus its "Invite code:" line). -> { ref, code } | null.
 */
export function parseGroupLink(text, opts) {
  const lines = String(text ?? "").split(/\r?\n/)
  let found = null, code = ""
  for (const line of lines) {
    const c = /^\s*invite code:\s*(\S+)\s*$/i.exec(line)
    if (c) { code = code || c[1]; continue }
    if (!found) found = oneLine(line, opts)
  }
  if (!found) return null
  return { ref: found.ref, code: found.code || code }
}
