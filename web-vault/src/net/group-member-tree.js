// Who invited whom among a group's members, shown read-only in group info (Logen 12-16; Apple #3779
// Models/Groups/RelayMemberTree.swift + RelayMemberTreeLoader.swift, gang pyramid adjust §2).
//
// - The group's members (39002) carry no inviter, and neither do a relay's 13534 / 8000.
// - pyramid's NIP-86 `listallowedpubkeys` does: one entry per member, reason "invited by root" or
//   "invited by nostr:npub1…, nostr:npub1…". Any NIP-98-signed caller may ask (no root check in pyramid v1.5.x), and it
//   only reads. Nothing here ever adds anyone.
// - Without that answer (an account that can't sign, another kind of relay, an error) the list is flat.
//
// Pure apart from loadInviters (one signed POST, kept for a minute per relay and account).
import { decode } from "nostr-tools/nip19"

const HEX64 = /^[0-9a-f]{64}$/

/** The deepest indent shown; deeper members sit at this level. */
export const MAX_DEPTH = 6
/** How long one answer is kept, so reopening group info doesn't sign again. */
export const KEEP_MS = 60_000
/** How long the relay gets to answer. */
export const DEADLINE_MS = 10_000
/** At most this much of the answer is read. */
const MAX_BYTES = 2 * 1024 * 1024

export const LIST_BODY = JSON.stringify({ method: "listallowedpubkeys", params: [] })
export const RPC_TYPE = "application/nostr+json+rpc"

/** The relay's NIP-86 address: its own URL over http(s), path kept. null for anything else. */
export function managementUrl(relay) {
  let u
  try { u = new URL(String(relay ?? "")) } catch { return null }
  const scheme = u.protocol === "wss:" ? "https:" : u.protocol === "ws:" ? "http:" : null
  if (!scheme || !u.hostname) return null
  const path = u.pathname.replace(/\/+$/, "")
  return `${scheme}//${u.host.toLowerCase()}${path || "/"}`
}

/** "invited by root, nostr:npub1…" -> the npubs' hex keys, root left out. */
export function invitersFromReason(reason) {
  let text = String(reason ?? "").trim()
  const prefix = "invited by "
  if (!text.toLowerCase().startsWith(prefix)) return []
  text = text.slice(prefix.length)
  const out = []
  for (const part of text.split(",")) {
    let token = part.trim().toLowerCase()
    if (token.startsWith("nostr:")) token = token.slice(6)
    let hex = null
    if (token.startsWith("npub1")) {
      try { const d = decode(token); if (d.type === "npub") hex = d.data } catch {}
    } else if (HEX64.test(token)) hex = token
    if (hex && !out.includes(hex)) out.push(hex)
  }
  return out
}

/** Each member's inviters from the relay's answer (parsed JSON): Map pubkey -> [inviter]. null when it isn't one (an
 *  error, or a relay that doesn't do the method). An inviter of "root" means the relay itself: the member is at the top. */
export function invitersFromResponse(obj) {
  if (!obj || typeof obj !== "object" || (typeof obj.error === "string" && obj.error) || !Array.isArray(obj.result)) return null
  const out = new Map()
  for (const entry of obj.result) {
    const key = String(entry?.pubkey ?? "").toLowerCase()
    if (!HEX64.test(key)) continue
    out.set(key, invitersFromReason(entry?.reason))
  }
  return out
}

/**
 * The tree as rows, top first: [{ pubkey, depth, parent, invitedBy }]. Each member sits under their first inviter who
 * is also shown; anyone the answer doesn't name, or whose inviters aren't here, is at the top. `invitedBy` is every
 * inviter the relay named (shown or not), so a row lifted to the top can still say who invited them. Siblings keep
 * `members`' order (admins first, as the info lists them). A loop (A invited B, B invited A) has no top: shown flat
 * after the rest.
 */
export function treeRows(members, inviters) {
  const shown = new Set(members)
  const children = new Map(), top = [], parentOf = new Map()
  for (const m of members) {
    const live = (inviters.get(m) ?? []).filter(k => k !== m && shown.has(k))
    parentOf.set(m, live[0] ?? "")
    if (live.length) { if (!children.has(live[0])) children.set(live[0], []); children.get(live[0]).push(m) } else top.push(m)
  }
  const out = [], seen = new Set()
  const walk = (key, depth) => {
    if (seen.has(key)) return
    seen.add(key)
    out.push({ pubkey: key, depth: Math.min(depth, MAX_DEPTH), parent: parentOf.get(key) ?? "", invitedBy: inviters.get(key) ?? [] })
    for (const c of children.get(key) ?? []) walk(c, depth + 1)
  }
  for (const k of top) walk(k, 0)
  for (const k of members) if (!seen.has(k)) walk(k, 0)
  return out
}

/** No inviters known: everyone at the top, in `members`' order. */
export const flatRows = members => members.map(pubkey => ({ pubkey, depth: 0, parent: "", invitedBy: [] }))

/** The line under a row's name: who invited them besides the person they sit under. "" when nothing to add. Pure. */
export function inviterLine(row, nameOf) {
  const others = row.invitedBy.filter(k => k !== row.parent && k !== row.pubkey)
  if (!others.length) return ""
  return `${row.parent ? "Also invited by" : "Invited by"} ${others.map(nameOf).join(", ")}`
}

// ---- The read ----

/** sha256 of `text` as hex (NIP-98 `payload`). */
async function sha256Hex(text) {
  const d = await globalThis.crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))
  return [...new Uint8Array(d)].map(b => b.toString(16).padStart(2, "0")).join("")
}

/** The kind 27235 template for the POST: `u` the management URL, `method` POST, `payload` the body's hash. */
export async function authTemplate(url, body, now = Math.floor(Date.now() / 1000)) {
  return { kind: 27235, content: "", created_at: now, tags: [["u", url], ["method", "POST"], ["payload", await sha256Hex(body)]] }
}

function authorization(signed) {
  const bytes = new TextEncoder().encode(JSON.stringify(signed))
  let bin = ""
  for (const b of bytes) bin += String.fromCharCode(b)
  return "Nostr " + btoa(bin)
}

/** Swappable for tests. */
export const treeNet = { fetch: (...a) => globalThis.fetch(...a) }
const cache = new Map() // `${account}|${relay}` -> { at, inviters }

/** Forget every kept answer (tests, sign-out). */
export function clearTreeCache() { cache.clear() }

/** A kept answer still fresh enough to show without signing. */
export function cachedInviters(account, relay, now = Date.now()) {
  const hit = cache.get(`${account}|${relay}`)
  return hit && now - hit.at < KEEP_MS ? hit.inviters : null
}

/**
 * Asks `relay` who invited whom: one NIP-86 `listallowedpubkeys`, signed by the account (a NIP-98 kind 27235 that
 * names only this URL, POST and this body). `signer` is the session's account signer; `checkSigned` (sync.js) checks it
 * signed what it was given as `account`. -> Map pubkey -> [inviter], or null (can't sign, refused, no answer, not
 * pyramid): the caller then shows a flat list.
 */
export async function loadInviters({ relay, account, signer, checkSigned, now = () => Date.now() }) {
  const me = String(account ?? "").toLowerCase()
  if (!HEX64.test(me) || !signer || signer.readOnly) return null
  const hit = cachedInviters(me, relay, now())
  if (hit) return hit
  const url = managementUrl(relay)
  if (!url) return null
  let signed
  try {
    const template = await authTemplate(url, LIST_BODY, Math.floor(now() / 1000))
    signed = await signer.signEvent(template)
    if (checkSigned) signed = checkSigned(signed, template, me)
    if (signed?.pubkey !== me || signed.kind !== 27235) return null
  } catch { return null }
  let obj
  const ctl = typeof AbortController === "function" ? new AbortController() : null
  const t = setTimeout(() => ctl?.abort(), DEADLINE_MS)
  try {
    const res = await treeNet.fetch(url, {
      method: "POST", body: LIST_BODY, signal: ctl?.signal, credentials: "omit", referrerPolicy: "no-referrer",
      headers: { "Content-Type": RPC_TYPE, Authorization: authorization(signed) },
    })
    if (!res.ok) return null
    const text = await res.text()
    if (text.length > MAX_BYTES) return null
    obj = JSON.parse(text)
  } catch { return null } finally { clearTimeout(t) }
  const inviters = invitersFromResponse(obj)
  if (inviters) cache.set(`${me}|${relay}`, { at: now(), inviters })
  return inviters
}
