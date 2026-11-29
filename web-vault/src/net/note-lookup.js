// One note by id that the user's relays and the link's hints don't have: ask its author's own write relays (their
// kind 10002), a few at a time with a short wait, as a nevent from poster.place whose note lives only on the author's
// relay.bnos.space / soloco.nl / nostr.data.haus (Logen 97b6186e, 2026-11-29). Used by an opened nevent (search paste,
// a quote card's tap), quoted notes (quotes.js) and a reply's parent preview. Read-only: nothing is signed, and the
// relays found here are only read from, never added to the user's own list.
import { isDead, pool, uniq } from "./pool.js"
import { publicRelay } from "./parent-hints.js"
import { followOutboxes, relayKey } from "./relay-suggestions.js"
import { verifiedCopy } from "./thread.js"

export const MAX_OUTBOX = 8 // author write relays asked at most
export const OUTBOX_BATCH = 3 // asked side by side
export const OUTBOX_WAIT_MS = 4000 // per batch

export { publicRelay }

// What an opened reference knew about its note: { relays, author, event } by id, so the thread screen (which is
// opened by bare id, #/thread/<id>) still has the nevent's hints and author.
const refs = new Map()
export function rememberNoteRef(id, { relays = [], author = null, event = null } = {}) {
  if (!/^[0-9a-f]{64}$/.test(id ?? "")) return
  const had = refs.get(id) ?? {}
  refs.set(id, { relays: uniq([...(had.relays ?? []), ...relays]), author: author ?? had.author ?? null, event: event ?? had.event ?? null })
}
export const noteRefOf = id => refs.get(id) ?? null

/** Up to MAX_OUTBOX of `author`'s public write relays not in `asked`. -> [url] */
export async function authorOutboxRelays(author, { vault, relays = [], query, outboxes = followOutboxes }, asked = []) {
  if (!author) return []
  const outbox = await outboxes({ vault, follows: [author], relays, query }).catch(() => new Map())
  const skip = new Set(asked.map(relayKey))
  return uniq((outbox.get(author) ?? []).filter(u => publicRelay(u) && !isDead(u) && !skip.has(relayKey(u)))).slice(0, MAX_OUTBOX)
}

/** Ask `urls` OUTBOX_BATCH at a time; stop at the first batch that brings back what `want` accepts. -> event | null */
export async function askInBatches(urls, filter, want, { query, wait = OUTBOX_WAIT_MS, pick = evs => evs[0] ?? null } = {}) {
  for (let i = 0; i < urls.length; i += OUTBOX_BATCH) {
    const at = urls.slice(i, i + OUTBOX_BATCH)
    const evs = (await Promise.resolve(query(at, filter, { maxWait: wait, first: want })).catch(() => []))
      .map(verifiedCopy).filter(ev => ev && want(ev))
    const got = pick(evs)
    if (got) return got
  }
  return null
}

/** The note `id`, when the usual relays missed it: the event an opened card already carried, then the remembered
 *  hints, then the author's write relays. `asked` are the relays already tried. -> verified event | null */
export async function fetchNoteFromAuthor(id, { author = null, hints = [], asked = [], vault, relays = [], query = (r, f, o) => pool.querySync(r, f, o), outboxes = followOutboxes } = {}) {
  const ref = noteRefOf(id)
  const want = ev => ev?.id === id
  if (ref?.event && want(ref.event) && verifiedCopy(ref.event)) return ref.event
  const seen = new Set(asked.map(relayKey))
  const fresh = uniq([...hints, ...(ref?.relays ?? [])].filter(u => publicRelay(u) && !isDead(u) && !seen.has(relayKey(u))))
  const filter = { ids: [id] }
  const fromHints = fresh.length ? await askInBatches(fresh, filter, want, { query }) : null
  if (fromHints) return fromHints
  const who = author ?? ref?.author
  const out = await authorOutboxRelays(who, { vault, relays, query, outboxes }, [...asked, ...fresh])
  return out.length ? askInBatches(out, filter, want, { query }) : null
}
