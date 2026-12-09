// The user's Never Connect list (kind 10006, NIP-51), as the iPhone keeps it (RelayBlocklist): the pool refuses to open
// a socket to anything on it. A relay with no path blocks every path on that host and port (wss://relay.example also
// covers wss://relay.example/inbox, not wss://relay.example:8443). Relays that aren't public (loopback, LAN, .onion,
// .local, plain ws://) are never blocked: the user's own vault relay lives there (RelayMatrix.isPublicRelay).
// Kept per account in this browser too, so it holds from the first socket of the next visit, before Haven is up.

import { isPublicRelayUrl } from "./public-relay.js"

const KEY = "nv-never-connect"

const parse = url => {
  try {
    const u = new URL(String(url).trim())
    if (u.protocol !== "wss:" && u.protocol !== "ws:") return null
    const host = u.hostname.toLowerCase(), port = u.port, path = u.pathname.replace(/\/+$/, "")
    return { scheme: u.protocol, host, authority: port ? `${host}:${port}` : host, key: `${u.protocol}//${port ? `${host}:${port}` : host}${path}`, path }
  } catch { return null }
}

/** The iPhone's RelayMatrix.isPublicRelay: wss on a public host (public-relay.js: not loopback however spelled, LAN,
 *  link-local, CGNAT, .onion, .local, .fips or a one-word name; a trailing dot hides nothing). */
export const isPublicRelay = url => isPublicRelayUrl(url)

/** Whether a saved entry is enforced. Wider than isPublicRelay, which only gates adding a new entry: an entry saved
 *  before the stricter policy (a .ts.net, CGNAT, .fips, .lan or .corp host) must stay blocked. Only what the vault
 *  relay itself can be (plain ws://, one-word host, localhost, .local, .onion, loopback and home-network IPv4) is
 *  never blocked, as before. */
function enforced(url, p) {
  if (isPublicRelay(url)) return true
  const h = p.host.replace(/^\[|\]$/g, "").replace(/\.+$/, "")
  if (p.scheme !== "wss:" || !h.includes(".")) return false
  if (h === "localhost" || h.endsWith(".onion") || h.endsWith(".local")) return false
  if (["127.", "10.", "192.168.", "0.", "169.254."].some(x => h.startsWith(x))) return false
  const m = /^172\.(\d+)\./.exec(h)
  return !(m && +m[1] >= 16 && +m[1] <= 31)
}

/** A matcher for `urls`: -> url => whether it is blocked. */
export function blocklist(urls = []) {
  const keys = new Set(), authorities = new Set()
  for (const u of urls) {
    const p = parse(u)
    if (!p || !enforced(u, p)) continue
    keys.add(p.key)
    if (!p.path) authorities.add(`${p.scheme}${p.authority}`)
  }
  const blocked = url => {
    const p = parse(url)
    return !!p && (keys.has(p.key) || authorities.has(`${p.scheme}${p.authority}`))
  }
  blocked.size = keys.size
  return blocked
}

/** The list's relays from a kind 10006's `relay` tags. */
export const neverConnectUrls = ev => (ev?.tags ?? []).filter(t => t[0] === "relay" && /^wss?:\/\//i.test(t[1] ?? "")).map(t => t[1].trim())

export function readKept(pubkey, storage = globalThis.localStorage) {
  try { const v = JSON.parse(storage?.getItem(`${KEY}:${pubkey}`) ?? "[]"); return Array.isArray(v) ? v.filter(u => typeof u === "string") : [] } catch { return [] }
}
export function keep(pubkey, urls, storage = globalThis.localStorage) {
  if (!pubkey) return
  try { urls.length ? storage?.setItem(`${KEY}:${pubkey}`, JSON.stringify(urls)) : storage?.removeItem(`${KEY}:${pubkey}`) } catch {}
}
