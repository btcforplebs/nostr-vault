// A podcast show, episode or publisher as NIP-73 names it (Audio plan B4; iPhone PodcastID.swift, Android
// PodcastId.kt), so a note, a like, a zap or a NIP-22 comment can point at it with `i`/`k` tags:
//   show      ["i","podcast:guid:<feed guid>",hint]           + ["k","podcast:guid"]
//   episode   ["i","podcast:item:guid:<item guid>",hint]      + ["k","podcast:item:guid"]
//   publisher ["i","podcast:publisher:guid:<guid>",hint]      + ["k","podcast:publisher:guid"]
// GUIDs are opaque strings compared exactly: item GUIDs are often URLs, not UUIDs.
// Spec: https://github.com/nostr-protocol/nips/blob/master/73.md
// An ID is a plain object { type: "show" | "episode" | "publisher", guid }.

export const SHOW_PREFIX = "podcast:guid:"
export const EPISODE_PREFIX = "podcast:item:guid:"
export const PUBLISHER_PREFIX = "podcast:publisher:guid:"

const PREFIX = { show: SHOW_PREFIX, episode: EPISODE_PREFIX, publisher: PUBLISHER_PREFIX }
// Longest prefix first, so the order never matters by accident.
const READ_ORDER = [["episode", EPISODE_PREFIX], ["publisher", PUBLISHER_PREFIX], ["show", SHOW_PREFIX]]

export const showId = guid => ({ type: "show", guid })
export const episodeId = guid => ({ type: "episode", guid })
export const publisherId = guid => ({ type: "publisher", guid })

/** The `k` tag value: "podcast:guid", "podcast:item:guid" or "podcast:publisher:guid". */
export const podcastKind = id => PREFIX[id.type].slice(0, -1)

/** The `i` tag value: the prefix and the GUID. */
export const podcastValue = id => PREFIX[id.type] + id.guid

export const sameId = (a, b) => !!a && !!b && a.type === b.type && a.guid === b.guid

/** The `i` and `k` tags for an event about this item. `hint` is a URL a client may open. */
export function podcastTags(id, hint) {
  return [hint ? ["i", podcastValue(id), hint] : ["i", podcastValue(id)], ["k", podcastKind(id)]]
}

/** The NIP-22 root tags (`I`/`K`) for a top-level comment on this item. */
export const podcastRootTags = (id, hint) => podcastTags(id, hint).map(([n, ...rest]) => [n.toUpperCase(), ...rest])

/** Reads an `i` tag value. Null for another namespace or an empty GUID. */
export function podcastIdFromValue(value) {
  const s = String(value ?? "")
  for (const [type, prefix] of READ_ORDER) {
    if (!s.startsWith(prefix)) continue
    const guid = s.slice(prefix.length)
    return guid ? { type, guid } : null
  }
  return null
}

/** Every podcast ID in an event's lowercase `i` tags, with each tag's URL hint, in order, no repeats.
 *  -> [{ id, hint }] */
export function podcastIdsInTags(tags) {
  const seen = new Set(), out = []
  for (const t of Array.isArray(tags) ? tags : []) {
    if (!Array.isArray(t) || t.length < 2 || t[0] !== "i") continue
    const id = podcastIdFromValue(t[1])
    if (!id || seen.has(podcastValue(id))) continue
    seen.add(podcastValue(id))
    out.push({ id, hint: t[2] ? String(t[2]) : null })
  }
  return out
}

/** The podcast namespace's UUIDv5 namespace for feed GUIDs (guid.md). */
const FEED_GUID_NAMESPACE = "ead4c236-bf58-58c6-a2c6-a6b28d128cb6"

/** The GUID a feed has when it carries no `<podcast:guid>`: a UUIDv5 of the feed URL with its scheme and trailing
 *  slashes taken off, as the namespace defines. Lowercase, as the spec's examples are. */
export function feedGuid(feedUrl) {
  let s = String(feedUrl ?? "").trim()
  const at = s.indexOf("://")
  if (at >= 0) s = s.slice(at + 3)
  return uuidV5(FEED_GUID_NAMESPACE, s.replace(/\/+$/, ""))
}

/** RFC 4122 §4.3 name-based UUID, SHA-1 flavour. */
export function uuidV5(namespace, name) {
  const ns = namespace.replace(/-/g, "").match(/../g).map(h => parseInt(h, 16))
  const h = sha1([...ns, ...new TextEncoder().encode(name)]).slice(0, 16)
  h[6] = (h[6] & 0x0f) | 0x50
  h[8] = (h[8] & 0x3f) | 0x80
  const hex = h.map(b => b.toString(16).padStart(2, "0")).join("")
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

/** SHA-1 (FIPS 180-4) of a byte array, synchronous: only for UUIDv5 names, never for security. -> byte array */
export function sha1(bytes) {
  const len = bytes.length, words = new Uint32Array((((len + 8) >> 6) + 1) * 16)
  for (let i = 0; i < len; i++) words[i >> 2] |= bytes[i] << (24 - (i % 4) * 8)
  words[len >> 2] |= 0x80 << (24 - (len % 4) * 8)
  words[words.length - 1] = len * 8
  let [a0, b0, c0, d0, e0] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0]
  const w = new Uint32Array(80), rotl = (x, n) => (x << n) | (x >>> (32 - n))
  for (let off = 0; off < words.length; off += 16) {
    for (let t = 0; t < 80; t++) w[t] = t < 16 ? words[off + t] : rotl(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1)
    let a = a0, b = b0, c = c0, d = d0, e = e0
    for (let t = 0; t < 80; t++) {
      const [f, k] = t < 20 ? [(b & c) | (~b & d), 0x5a827999] : t < 40 ? [b ^ c ^ d, 0x6ed9eba1]
        : t < 60 ? [(b & c) | (b & d) | (c & d), 0x8f1bbcdc] : [b ^ c ^ d, 0xca62c1d6]
      const tmp = (rotl(a, 5) + f + e + k + w[t]) >>> 0
      e = d; d = c; c = rotl(b, 30) >>> 0; b = a; a = tmp
    }
    a0 = (a0 + a) >>> 0; b0 = (b0 + b) >>> 0; c0 = (c0 + c) >>> 0; d0 = (d0 + d) >>> 0; e0 = (e0 + e) >>> 0
  }
  return [a0, b0, c0, d0, e0].flatMap(x => [x >>> 24, (x >>> 16) & 255, (x >>> 8) & 255, x & 255])
}
