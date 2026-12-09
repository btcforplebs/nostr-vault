// Which relays someone else may point this browser at: `wss://` (or, where a caller allows it, `ws://`) on a host on
// the public internet. A tagged person's inbox list, a note author's outbox relays, a poll's relays and a zap
// receipt's relays all come from other people, so none of them may make the app dial this machine (where a vault
// relay listens), the home network or the FIPS mesh (the npub in a `.fips` name would go to DNS).
// Apple twin: Models/PublicRelayPolicy.swift (#3234); Android: util/LocalHost.kt + InboxTargets.isPublicRelay (#3235).
// Pure: no network. The user's own vault relay is never judged here: own-relays.js and publishRelays keep it apart.
import { isLoopbackHost } from "./group-ref.js"

/** Names that only mean something on a local network (or the mesh, or Tor), never a public relay's. */
const LOCAL_SUFFIX = /(^|\.)(localhost|local|lan|home\.arpa|internal|intranet|corp|private|onion|fips|ts\.net)$/

/** `host` lower-cased, without `[ ]` and without trailing dots: `localhost.` and `nas.local.` are what they look like. */
export const normalizedHost = host => String(host ?? "").toLowerCase().replace(/^\[|\]$/g, "").replace(/\.+$/, "")

/** IPv4 dotted quad in a private, loopback, link-local, CGNAT (Tailscale), benchmark (198.18/15) or IETF-reserved range. */
function privateV4(p) {
  return p[0] === 0 || p[0] === 10 || p[0] === 127 || (p[0] === 169 && p[1] === 254) || (p[0] === 172 && p[1] >= 16 && p[1] <= 31) ||
    (p[0] === 192 && p[1] === 168) || (p[0] === 100 && p[1] >= 64 && p[1] <= 127) || (p[0] === 192 && p[1] === 0 && p[2] === 0) ||
    (p[0] === 198 && (p[1] === 18 || p[1] === 19)) ||
    p[0] >= 224
}

/** A host on the public internet: not this machine, a LAN or link-local address, a local-only or mesh name, or a
 *  single-label name. IPv6 literals: anything under ::/16 (loopback, IPv4-mapped, IPv4-compatible), NAT64 64:ff9b::,
 *  unique-local fc00::/7, link-local fe80::/10, multicast ff00::/8 and 6to4 2002::/16 are refused. URL has already written every IPv4 form as a dotted
 *  quad and compressed every IPv6 form. */
export function isPublicHost(host) {
  const h = normalizedHost(host)
  if (!h || isLoopbackHost(h)) return false
  if (h.includes(":")) return !(/^::/.test(h) || /^64:ff9b:/.test(h) || /^f[cd][0-9a-f]{0,2}:/.test(h) || /^fe[89ab][0-9a-f]?:/.test(h) || /^ff[0-9a-f]{0,2}:/.test(h) || /^2002:/.test(h))
  if (!h.includes(".") || LOCAL_SUFFIX.test(h)) return false
  const p = h.split(".")
  if (p.length === 4 && p.every(n => /^\d{1,3}$/.test(n))) return !privateV4(p.map(Number))
  return true
}

/** The longest relay URL taken from someone else's event. */
export const MAX_RELAY_URL = 256

/** True when `url` is a relay on a public host: `wss://`, or `ws://` too with `plain`. No user or password. */
export function isPublicRelayUrl(url, { plain = false } = {}) {
  const raw = String(url ?? "").trim()
  if (!raw || raw.length > MAX_RELAY_URL) return false
  let u
  try { u = new URL(raw) } catch { return false }
  if (u.protocol !== "wss:" && !(plain && u.protocol === "ws:")) return false
  if (u.username || u.password) return false
  return isPublicHost(u.hostname)
}
