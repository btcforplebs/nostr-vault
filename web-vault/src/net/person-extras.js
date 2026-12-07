// What someone else's profile asks for besides its notes (PersonScreen): when, and of which relays. Profile load audit
// 2026-12-07 #6: one open sent 50-237 asks, Articles, Shop, Music, Tagged and the live watch on ~7 relays each, all at
// once with the notes' own; on a slow line they stood in front of them, and the user's own read relays (inboxes)
// answered "rate-limited: no one should be making so many requests".
import { DEFAULT_RELAYS, uniq } from "./pool.js"

/** The hidden tabs' asks wait for the first notes drawn, at most this long. */
export const EXTRAS_WAIT_MS = 2000

/** -> { p, go }: `p` resolves once `go()` is called (the first notes are drawn) or after `waitMs`, whichever is first. */
export function notesGate(waitMs = EXTRAS_WAIT_MS, timer = setTimeout) {
  let go
  const p = new Promise(r => { go = r })
  timer(go, waitMs)
  return { p, go }
}

/** Their write relays and the defaults: where their own posts (articles, listings, songs) are. */
export const theirWriteRelays = lists => uniq([...(lists?.relays?.write ?? []), ...DEFAULT_RELAYS])
/** Their read relays (NIP-65 sends mentions there) and the defaults: where notes that tag them are. */
export const theirReadRelays = lists => uniq([...(lists?.relays?.read ?? []), ...DEFAULT_RELAYS])
