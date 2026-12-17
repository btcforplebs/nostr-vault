// FIPS signer links (Meshign, Amber FIPS): a bunker:// link that names a FIPS node instead of a relay.
//   bunker://<signer-hex>?fips=<node npub>&fips_port=<mesh port>&secret=<one-time>
// Rules: NIP-46 FIPS draft §2 and PLANS/MESHIGN_FIPS_LOGIN_SPEC_2026_12_17.md §1.1, the same as Apple's BunkerURI and
// Android's FipsSignerLink; test/fips-link.test.mjs runs fips-signer-kit vectors/links.json.
// - Mesh only: a link that names any fips key never reaches a relay, not even its own relay=.
// - A broken fips part (bad npub, bad or doubled port, doubled node or secret, an address that isn't private or mesh,
//   more than 4 addresses, neither port nor address, a bad escape) refuses the whole link.
// - Keys are compared case-insensitively after percent-decoding.
import { decode as nip19Decode } from "nostr-tools/nip19"

const FIPS_KEYS = new Set(["fips", "fips_addr", "fips_port"])
export const MAX_FIPS_ADDRS = 4

/** The link without spaces, `bunker:` as `bunker://`, or null when it isn't a bunker link at all. */
function bunkerText(uri) {
  const text = String(uri ?? "").trim()
  if (/^bunker:\/\//i.test(text)) return "bunker://" + text.slice(9)
  if (/^bunker:/i.test(text)) return "bunker://" + text.slice(7)
  return null
}

const decodeKey = raw => { try { return decodeURIComponent(raw) } catch { return raw } }

/** Whether `uri` is a bunker link that names a FIPS part at all, parseable or not. */
export function namesFips(uri) {
  const text = bunkerText(uri)
  if (!text) return false
  const q = text.includes("?") ? text.slice(text.indexOf("?") + 1) : ""
  return q.split("&").some(part => FIPS_KEYS.has(decodeKey(part.split("=")[0]).trim().toLowerCase()))
}

class BrokenLink extends Error {}
const broken = why => { throw new BrokenLink(why) }

function isNodeNpub(s) {
  if (!/^npub1[023456789acdefghjklmnpqrstuvwxyz]{58}$/.test(s)) return false
  try { return nip19Decode(s).type === "npub" } catch { return false }
}

/**
 * `ip:port` (IPv6 as `[ip]:port`) with a port 1-65535 and an IP that stays off the internet: 10/8, 172.16/12,
 * 192.168/16, 100.64/10, or IPv6 fc00::/7. No names, zones, embedded IPv4 or leading zeros. Twin of Apple's
 * BunkerURI.isMeshHostPort and Android's FipsSignerLink.isMeshHostPort.
 */
export function isMeshHostPort(s) {
  const colon = s.lastIndexOf(":")
  if (colon <= 0) return false
  const portText = s.slice(colon + 1)
  if (!/^[0-9]+$/.test(portText)) return false
  const port = Number(portText)
  if (port < 1 || port > 65535) return false
  const host = s.slice(0, colon)
  if (host.startsWith("[") && host.endsWith("]")) {
    const v6 = host.slice(1, -1)
    if (!v6.includes(":") || !/^[0-9a-fA-F:]+$/.test(v6)) return false
    let norm
    try { norm = new URL(`http://[${v6}]/`).hostname } catch { return false }
    const first = norm.slice(1, -1).split(":")[0]
    if (!first) return false // starts with "::": the first byte is 0
    const word = parseInt(first, 16)
    return ((word >> 8) & 0xfe) === 0xfc
  }
  const parts = host.split(".")
  if (parts.length !== 4) return false
  const b = []
  for (const p of parts) {
    if (!/^[0-9]{1,3}$/.test(p) || String(Number(p)) !== p || Number(p) > 255) return false
    b.push(Number(p))
  }
  return b[0] === 10 || (b[0] === 172 && (b[1] & 0xf0) === 16) || (b[0] === 192 && b[1] === 168) || (b[0] === 100 && (b[1] & 0xc0) === 64)
}

/**
 * A FIPS link's parts `{ signer, node, port, addrs, secret }`, or null when `uri` isn't a FIPS link (a relay link or
 * not a bunker link). Throws an Error whose `broken` is true when it names FIPS but is broken.
 */
export function parseFipsLink(uri) {
  if (!namesFips(uri)) return null
  try {
    const text = bunkerText(uri)
    const body = text.slice("bunker://".length)
    const at = body.indexOf("?")
    const signer = (at < 0 ? body : body.slice(0, at)).replace(/\/+$/, "").toLowerCase()
    if (!/^[0-9a-f]{64}$/.test(signer)) broken("signer pubkey not 64 hex")
    const params = []
    for (const part of (at < 0 ? "" : body.slice(at + 1)).split("&")) {
      if (!part) continue
      const eq = part.indexOf("=")
      const raw = [eq < 0 ? part : part.slice(0, eq), eq < 0 ? "" : part.slice(eq + 1)]
      let k, v
      try { k = decodeURIComponent(raw[0]); v = decodeURIComponent(raw[1]) } catch { broken("a bad escape") }
      params.push([k.trim().toLowerCase(), v])
    }
    const all = key => params.filter(([k]) => k === key).map(([, v]) => v)
    const nodes = all("fips"), ports = all("fips_port"), secrets = all("secret")
    const addrs = all("fips_addr").map(a => a.trim())
    if (nodes.length !== 1) broken(nodes.length ? "two nodes" : "no node")
    const node = nodes[0].trim()
    if (!isNodeNpub(node)) broken("bad node npub")
    if (ports.length > 1) broken("two ports")
    if (secrets.length > 1) broken("two secrets")
    let port = null
    if (ports.length) {
      const t = ports[0].trim()
      if (!/^[0-9]+$/.test(t) || Number(t) < 1 || Number(t) > 65535) broken(`bad port '${ports[0]}'`)
      port = Number(t)
    }
    if (addrs.length > MAX_FIPS_ADDRS) broken("more than four addresses")
    for (const a of addrs) if (!isMeshHostPort(a)) broken(`address ${a} is not private or mesh`)
    if (!addrs.length && port == null) broken("no address and no port")
    return { signer, node, port: port ?? 80, addrs, secret: secrets.length ? secrets[0] : null }
  } catch (e) {
    if (e instanceof BrokenLink) { const err = new Error(`This FIPS signer link is broken (${e.message}). Copy a new one from your signer app.`); err.broken = true; throw err }
    throw e
  }
}

/** The only "relay" a FIPS signer is reached on: its node's mesh name and port, through this device's FIPS Node. */
export const fipsRelayUrl = link => `ws://${link.node}.fips:${link.port}`

/** Whether a saved bunker relay is a FIPS mesh URL (a session signed in with a FIPS link). */
export const isFipsRelayUrl = url => /^ws:\/\/npub1[0-9a-z]{58}\.fips(:\d+)?\/?$/i.test(String(url ?? ""))

/**
 * Why this page can't reach a FIPS signer, or "". The mesh socket is plain ws:// (the FIPS mesh encrypts it), which a
 * browser refuses from an https page (mixed content), and a bunker sign-in needs a secure page to seal its key
 * (keyring.js). Both hold only on a page from this computer: http://localhost or 127.0.0.1, with FIPS Node running.
 */
export function fipsPageProblem(loc = globalThis.location) {
  if (loc?.protocol === "https:") return "FIPS signer links work in Nostr Vault opened on this computer (http://localhost) with FIPS Node running. This https page can't open a mesh connection, and nothing was sent to a relay."
  return ""
}
