// The people a message names with nostr:npub / nostr:nprofile (NIP-21/27), for drawing their names in Messages.
import { decode } from "nostr-tools/nip19"

const REF = /nostr:((?:npub|nprofile)1[02-9ac-hj-np-z]+)/gi
const HEX64 = /^[0-9a-f]{64}$/

/** Each pubkey `text` names with nostr:npub / nostr:nprofile, once, in order. Bad bech32 is skipped. */
export function mentionedPubkeys(text) {
  const out = []
  for (const [, ref] of String(text ?? "").matchAll(REF)) {
    let pk = ""
    try { const d = decode(ref.toLowerCase()); pk = d.type === "npub" ? d.data : d.type === "nprofile" ? d.data.pubkey : "" } catch {}
    if (HEX64.test(pk) && !out.includes(pk)) out.push(pk)
  }
  return out
}

/** { pubkey: name } for the people `text` names whose kind 0 is already known (`profile(pk)` reads memory only, never
 *  the network): what a private message may show of them. Names are cut to 80 characters. */
export function knownNames(text, profile) {
  const out = {}
  for (const pk of mentionedPubkeys(text)) {
    const name = profile?.(pk)?.name
    if (typeof name === "string" && name.trim()) out[pk] = name.slice(0, 80)
  }
  return out
}
