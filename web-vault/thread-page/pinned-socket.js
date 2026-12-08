// The page server's WebSocket: the relay's name is kept for the Host header and TLS (SNI and the certificate check),
// but the TCP connection goes to an address relay-gate.js has checked (and pinned, when `dialable` checked it first),
// never to a second, unchecked DNS answer. A redirect is never followed, and an IP literal in the URL (which skips the
// lookup) is judged as it is. Node's own WebSocket can't be given a lookup, so this is `ws`.
import { isIP } from "node:net"
import { lookup as dnsLookup } from "node:dns/promises"
import WebSocket from "ws"
import { checkedAddresses, isPrivateAddress } from "./relay-gate.js"

/** The biggest message a relay may send the page server (ws allows 100 MiB). A page read is events of a few KB. */
export const MAX_PAYLOAD = 1 << 20

/** A net.connect `lookup` that only ever hands back checked addresses. Answers both shapes net asks for: with
 *  `{ all: true }` (Happy Eyeballs, Node's default) a list, else one address. A refused name is an error. */
export function guardedLookup({ known = [], lookup = dnsLookup } = {}) {
  return (hostname, options, callback) => {
    if (typeof options === "function") { callback = options; options = {} }
    const opts = typeof options === "number" ? { family: options } : (options ?? {})
    checkedAddresses(hostname, { known, lookup }).then(addrs => {
      const want = opts.family === 4 || opts.family === 6 ? addrs.filter(a => a.family === opts.family) : addrs
      if (!want.length) {
        const err = Object.assign(new Error(`refused: ${hostname} has no public address`), { code: "ENOTFOUND", hostname })
        return callback(err, opts.all ? [] : undefined)
      }
      if (opts.all) return callback(null, want)
      callback(null, want[0].address, want[0].family)
    }, err => callback(err))
  }
}

/** A WebSocket class for SimplePool (`new Impl(url)`), dialling only checked addresses. `known`: host names of the
 *  service's own relays, looked up as they are. `Base`/`lookup` are injectable for tests. */
export function pinnedWebSocket({ known = [], lookup = dnsLookup, Base = WebSocket } = {}) {
  const guarded = guardedLookup({ known, lookup })
  return class PinnedWebSocket extends Base {
    constructor(url, protocols) {
      const host = new URL(String(url)).hostname.replace(/^\[|\]$/g, "")
      if (isIP(host) && isPrivateAddress(host)) throw new Error(`refused: ${host} is a private address`)
      super(url, protocols, { lookup: guarded, followRedirects: false, maxRedirects: 0, maxPayload: MAX_PAYLOAD })
      // ws throws an "error" no one listens for (and the process dies) when close() lands mid-handshake, which
      // nostr-tools does to a relay that is slow to connect. Its own onerror still hears every error.
      this.on("error", () => {})
    }
  }
}
