// Who a live stream (NIP-53 kind 30311) shows as live. Its `p` tag marked Host is written by whoever signs the event,
// so the person named there counts only when one of these holds:
//   (a) they signed the event themselves,
//   (b) a streaming service in LIVE_SERVICES signed it,
//   (c) the tag carries their NIP-53 proof.
// Otherwise the stream is its signer's. An event whose own signature is bad shows nobody. The same rule, and the same
// test cases (test/live-host-cases.json), as the iPhone, Mac and Android apps.
import { schnorr } from "@noble/curves/secp256k1.js"
import { sha256 } from "@noble/hashes/sha2.js"
import { hexToBytes, utf8ToBytes } from "@noble/hashes/utils.js"
import { verifyRelayEvent } from "../net/pool.js"

/** The keys streaming services sign their streamers' events with, each from the service's own /.well-known/nostr.json
 *  (NIP-05) and seen on its streams. */
export const LIVE_SERVICES = new Map([
  ["cf45a6ba1363ad7ed213a078e710d24115ae721c9b47bd1ebf4458eaefb4c2a5", "zap.stream"], // _@zap.stream
  ["85df822a86599ffbe8143db1e1e1bf2d162fa60fc685c65515963e67cfd7499f", "shosho.live"], // shobot@shosho.live
  ["849317bd734111b02d36091af6611ffb55b85a12364a9849bc14d41c6012f95d", "streamroad.money"], // _@streamroad.money
  ["d3495bbc01ac822936ee78943d0db59768278cf834f63d6a356f85823f7121ff", "letsfo.com"], // s1@letsfo.com (Let's Fo Live)
])
/** Guests' proofs checked per event: a check costs about a millisecond, and anyone can write a long list. */
const MAX_GUEST_PROOFS = 10
const HEX64 = /^[0-9a-f]{64}$/, HEX128 = /^[0-9a-f]{128}$/i

const hostTag = tags => tags.find(t => t.length >= 4 && t[0] === "p" && String(t[3]).toLowerCase() === "host" && t[1])
/** Who the event names as host: the first `p` tag marked Host, else its signer. Only a claim: for what to say on a
 *  stream's page and for blocking. liveHost says who counts as live. */
export const hostOf = (author, tags) => hostTag(tags)?.[1] ?? author

/** A NIP-53 proof: the 5th term of the person's `p` tag, their signature over the SHA-256 of the stream's address
 *  ("30311:<signer>:<d>", the d tag exactly as it is written). */
function proven(ev, [, pubkey, , , proof]) {
  const d = ev.tags.find(t => t.length >= 2 && t[0] === "d")?.[1]
  if (typeof d !== "string" || !HEX64.test(pubkey) || typeof proof !== "string" || !HEX128.test(proof)) return false
  try { return schnorr.verify(hexToBytes(proof), sha256(utf8ToBytes(`${ev.kind}:${ev.pubkey}:${d}`)), hexToBytes(pubkey)) } catch { return false }
}

function whoHosts(ev) {
  if (!verifyRelayEvent(ev)) return null
  const tag = hostTag(ev.tags), named = tag?.[1]
  if (!named || named === ev.pubkey || !HEX64.test(named)) return ev.pubkey
  return LIVE_SERVICES.has(ev.pubkey) || proven(ev, tag) ? named : ev.pubkey
}

const hosts = new WeakMap() // event -> its answer: the live lists ask again on every redraw
/** Who this stream shows as live: the named host when (a), (b) or (c) holds, else the signer. Null when the event's own
 *  signature is bad. */
export function liveHost(ev) {
  if (!hosts.has(ev)) hosts.set(ev, whoHosts(ev))
  return hosts.get(ev)
}

const guests = new WeakMap() // event -> Map(pubkey -> proven)
/** Whether someone else the event names (a speaker, a second host) gave their proof. */
export function provenGuest(ev, pubkey) {
  if (!guests.has(ev)) guests.set(ev, new Map())
  const known = guests.get(ev)
  if (!known.has(pubkey)) {
    const tag = ev.tags.find(t => t[0] === "p" && t[1] === pubkey && t[4])
    if (!tag || known.size >= MAX_GUEST_PROOFS) return false
    known.set(pubkey, proven(ev, tag))
  }
  return known.get(pubkey)
}
