// Which relays the page server may dial. A link's relay hint is chosen by whoever made the link, and the server dials
// it from inside its own network, so a name has to pass twice: safeRelay (fetch.js) refuses what the name itself shows
// (IP literals, localhost however it is spelled, local suffixes), and `dialable` here refuses a public-looking name
// whose DNS answer is this machine or a private network. The service's own relays (READ_RELAYS, PROFILE_RELAYS, the
// default group relay) are known and skip the lookup.
import { BlockList, isIP } from "node:net"
import { lookup as dnsLookup } from "node:dns/promises"

const blocked = new BlockList()
for (const [net, bits] of [
  ["0.0.0.0", 8], ["10.0.0.0", 8], ["100.64.0.0", 10], ["127.0.0.0", 8], ["169.254.0.0", 16], ["172.16.0.0", 12],
  ["192.0.0.0", 24], ["192.168.0.0", 16], ["198.18.0.0", 15], ["224.0.0.0", 4], ["240.0.0.0", 4],
]) blocked.addSubnet(net, bits, "ipv4")
// IPv6 forms that carry or reach an IPv4 address (or are retired) are refused whole, since any of them can point at
// this machine or its network: ::/96 IPv4-compatible (::7f00:1 is 127.0.0.1), ::ffff:0:0:0/96 SIIT-translated,
// 64:ff9b::/96 and 64:ff9b:1::/48 NAT64, 2002::/16 6to4, fec0::/10 site-local.
for (const [net, bits] of [
  ["::", 96], ["::ffff:0:0:0", 96], ["fc00::", 7], ["fe80::", 10], ["fec0::", 10], ["ff00::", 8], ["64:ff9b::", 96],
  ["64:ff9b:1::", 48], ["2002::", 16], ["2001:db8::", 32],
]) {
  blocked.addSubnet(net, bits, "ipv6")
}

/** An address the server must never dial: loopback, private (RFC 1918, ULA), link-local, CGNAT, multicast, reserved.
 *  A v4-mapped v6 address (`::ffff:10.0.0.1`) is judged as the v4 address it carries. */
export function isPrivateAddress(addr) {
  let a = String(addr ?? "").toLowerCase().replace(/^\[|\]$/g, "")
  const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/.exec(a)
  if (mapped) a = mapped[1]
  else if (/^::ffff:[0-9a-f]{1,4}:[0-9a-f]{1,4}$/.test(a)) {
    const [hi, lo] = a.slice(7).split(":").map(h => parseInt(h, 16))
    a = [hi >> 8, hi & 255, lo >> 8, lo & 255].join(".")
  }
  const family = isIP(a)
  if (!family) return true
  return blocked.check(a, family === 4 ? "ipv4" : "ipv6")
}

/** The addresses `host` resolves to, when every one is public; null otherwise (a name that doesn't resolve too).
 *  `lookup(host, { all: true })` -> [{ address, family }] is node:dns's, injectable for tests. */
export async function publicAddresses(host, lookup = dnsLookup) {
  try {
    const addrs = await lookup(host, { all: true, verbatim: true })
    if (!Array.isArray(addrs) || !addrs.length || addrs.some(a => isPrivateAddress(a?.address))) return null
    return addrs.map(a => ({ address: String(a.address), family: a.family === 6 || isIP(String(a.address)) === 6 ? 6 : 4 }))
  } catch { return null }
}

/** True when every address `host` resolves to is public. A name that doesn't resolve is refused too. */
export async function resolvesPublic(host, lookup = dnsLookup) {
  return (await publicAddresses(host, lookup)) !== null
}

// The rebind gap: a name checked here and then dialled by name is looked up a second time when the socket connects,
// and a DNS server that answers public first and private second (TTL 0) slips past the check. So the addresses a check
// passed are pinned, and the page's sockets (pinned-socket.js) connect to a pinned address, never to a fresh answer.
/** How long a checked answer is used before the name is looked up (and checked) again. */
export const PIN_TTL_MS = 60_000
const MAX_PINS = 2000
const pins = new Map() // host -> { addrs, at }

export function pinAddresses(host, addrs, now = Date.now()) {
  if (pins.size >= MAX_PINS) pins.delete(pins.keys().next().value)
  pins.delete(host)
  pins.set(host, { addrs, at: now })
}
export const clearPins = () => pins.clear()

/** The addresses a socket to `host` may connect to: the pinned ones while they are fresh, else a new lookup that has
 *  to pass the same check (and is pinned). A known relay (the service's own) is looked up as it is. -> [] when refused. */
export async function checkedAddresses(host, { known = [], lookup = dnsLookup, now = Date.now() } = {}) {
  host = String(host ?? "").toLowerCase().replace(/^\[|\]$/g, "")
  if (isIP(host)) return isPrivateAddress(host) ? [] : [{ address: host, family: isIP(host) }]
  const pin = pins.get(host)
  if (pin && now - pin.at < PIN_TTL_MS) return pin.addrs
  if (known.includes(host)) {
    try { return (await lookup(host, { all: true, verbatim: true })).map(a => ({ address: String(a.address), family: a.family === 6 ? 6 : 4 })) } catch { return [] }
  }
  const addrs = await publicAddresses(host, lookup)
  if (!addrs) return []
  pinAddresses(host, addrs, now)
  return addrs
}

/** The relays of `urls` (already through safeRelay) the server may dial: known ones as they are, the rest only when
 *  their name resolves to public addresses, which are pinned for the socket that follows. Order kept. */
export async function dialable(urls, { known = [], lookup = dnsLookup } = {}) {
  const knownHosts = new Set(known.map(u => { try { return new URL(u).host } catch { return "" } }))
  const ok = await Promise.all(urls.map(async u => {
    let p
    try { p = new URL(u) } catch { return false }
    if (knownHosts.has(p.host)) return true
    const host = p.hostname.toLowerCase().replace(/^\[|\]$/g, "")
    const addrs = await publicAddresses(host, lookup)
    if (addrs) pinAddresses(host, addrs)
    return !!addrs
  }))
  return urls.filter((_, i) => ok[i])
}
