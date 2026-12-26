// Which media server a sign-in (kind 24242) is for, as BUD-11 `server` tags. The Linux app's signer refuses to sign
// one that names no server.
import { isPublicHost } from "./public-relay.js"

const hostnameOf = url => { try { return new URL(url).hostname.toLowerCase() } catch { return "" } }
const isMesh = host => /\.fips\.?$/.test(host) // never dialled here (mesh-host.js), so never named

// Azzamo checks the tag against azzamo.media, not the address it is reached at, so its token names both (2026-12-24).
const ALSO_NAMED = { "blossom.azzamo.media": "azzamo.media" }

/** A `server` tag for each of `servers`, once a host. */
export const serverTags = servers => [...new Set((servers ?? []).map(hostnameOf).flatMap(h => [h, ALSO_NAMED[h] ?? h]))].filter(h => h && !isMesh(h)).map(h => ["server", h])

/** The servers one token is signed for when `server` is asked: every public one together, so trying the next costs no
 *  second signer prompt; one on this computer or the home network by itself, so no public server reads its address. */
export const sameToken = (server, servers) => isPublicHost(hostnameOf(server)) ? servers.filter(s => isPublicHost(hostnameOf(s))) : [server]

/** `sign(servers)` run once for each such group, when its first server is asked. -> server => its token. A failed one is
 *  asked for again. */
export function tokensFor(servers, sign) {
  const have = new Map()
  return async server => {
    const group = sameToken(server, servers), key = group.join(" ")
    if (!have.has(key)) have.set(key, sign(group))
    try { return await have.get(key) } catch (e) { have.delete(key); throw e }
  }
}
