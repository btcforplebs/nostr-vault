// What a Nostr song (36787 / 31337) is shared as (Apple SongShare.swift #3221, Android SongShare.kt): its naddr with up
// to three public relay hints, its nostrvault.app link, and the note "Post about this" starts the composer with
// ("Title by Artist", then nostr:naddr, which Nostr Vault draws as a playable card). Plus the NIP-18 q tags for the
// songs a note embeds, so other apps count it as a quote of the song.
import { naddrEncode } from "nostr-tools/nip19"
import { outboxKey } from "../net/feed-outbox-plan.js"
import { parseRef } from "../net/quotes.js"
import { SONG_KINDS } from "./nostr-music.js"

export const MAX_HINTS = 3
const SITE = "https://nostrvault.app"

/** `kind:pubkey:d` -> { kind, pubkey, d } for a song address, else null. */
export function songAddress(address) {
  const [k, pubkey, ...rest] = String(address ?? "").split(":")
  const kind = Number(k), d = rest.join(":")
  return SONG_KINDS.includes(kind) && /^[0-9a-f]{64}$/i.test(pubkey ?? "") && d ? { kind, pubkey: pubkey.toLowerCase(), d } : null
}

/** The song's naddr, hinting up to MAX_HINTS public relays (loopback, LAN and this device's relay left out: nobody
 *  else can reach them), once each. null for anything that isn't a song address. */
export function songNaddr(address, relays = []) {
  const a = songAddress(address)
  if (!a) return null
  const seen = new Set(), hints = []
  for (const r of relays ?? []) {
    const k = outboxKey(r)
    if (!k || seen.has(k)) continue
    seen.add(k); hints.push(String(r).trim())
    if (hints.length === MAX_HINTS) break
  }
  return naddrEncode({ kind: a.kind, pubkey: a.pubkey, identifier: a.d, relays: hints })
}

/** https://nostrvault.app/thread/<naddr>: the public post page reads an naddr as well as a nevent. */
export const songLink = naddr => (naddr ? `${SITE}/thread/${naddr}` : null)

/** "Title by Artist", then nostr:naddr on its own line. */
export function songNoteText({ title, artist, naddr }) {
  const name = String(artist ?? "").trim()
  const heading = name ? `${title} by ${name}` : String(title ?? "")
  return naddr ? `${heading}\n\nnostr:${naddr}` : heading
}

/** NIP-18 q tags for the songs a note's text embeds, once each: ["q", "36787:<pubkey>:<d>", <relay hint or "">]. */
export function songQuoteTags(content) {
  const out = [], seen = new Set()
  for (const m of String(content ?? "").matchAll(/nostr:(naddr1[a-z0-9]+)/gi)) {
    const q = parseRef(m[1].toLowerCase())
    if (q?.type !== "addr" || !SONG_KINDS.includes(q.kind)) continue
    const key = `${q.kind}:${q.pubkey}:${q.d}`
    if (seen.has(key)) continue
    seen.add(key); out.push(["q", key, q.relays[0] ?? ""])
  }
  return out
}
