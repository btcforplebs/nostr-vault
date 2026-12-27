// What fits in one request to a bunker. The request goes through the bunker's relay as an event, and relays take at most
// 64 KB by default (strfry): a bigger one is turned down there and never reaches the signer, which looks like a signer
// that is gone. A wrap that big holds some 20,000 letters or more (6,700 Chinese characters); anyone can send one, so it
// isn't asked about at all, only counted (dms.js `tooBig`).
import { v2 } from "nostr-tools/nip44"

export const BUNKER_EVENT_MAX = 65_536
const bytes = text => new TextEncoder().encode(text).length
/** How big the NIP-46 event asking to open `content` is: the request, padded and sealed (NIP-44), as base64, in an event. */
export function bunkerRequestBytes(content) {
  const request = bytes(JSON.stringify(content)) + 160 // the id, the method and the other person's key around it
  return Math.ceil((v2.utils.calcPaddedLen(request) + 71) / 3) * 4 + 450 // version, nonce, length and MAC; id, keys, tag and signature
}
export const fitsBunker = ev => bunkerRequestBytes(ev?.content ?? "") <= BUNKER_EVENT_MAX
