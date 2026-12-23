// The post behind a link in a message (components/MessageCard.jsx). Drawing the message reads this browser's vault and
// nothing else: no relay, no profile, no picture. A tap asks your own relays; a second, separate one asks the author's.
// A relay named inside the link is never asked: whoever sent the message picked it.
import { pool, uniq } from "./pool.js"
import { matches, getQuote, quoteKey, quoteSource } from "./quotes.js"
import { actionContext, isDeleted } from "./actions.js"
import { askInBatches, authorOutboxRelays } from "./note-lookup.js"
import { repostedNote, verifiedCopy } from "./thread.js"

const MAX_WAIT_MS = 6000
// What this page has found, so a card drawn again (the chat scrolled, a new message) is filled at once. Memory only:
// which links a private message held is never written anywhere.
const found = new Map() // quoteKey -> { ev } | { deleted: true }
export const heldRef = q => found.get(quoteKey(q)) ?? null
/** Tests only. */
export const forgetRefs = () => found.clear()

/** Your own relays: the ones your account reads from. */
export const ownRelays = () => uniq(actionContext()?.account?.relays?.read ?? [])

const filterOf = q => (q.type === "note" ? { ids: [q.id] } : { kinds: [q.kind], authors: [q.pubkey], "#d": [q.d] })
const newest = evs => evs.reduce((best, ev) => (ev && (!best || ev.created_at > best.created_at) ? ev : best), null)

// Whose deletion counts: the author of the post found, or of an address. A post not found has no author to go by: the
// one a link names is only what its sender wrote.
const deleterOf = (q, ev) => ev?.pubkey ?? (q.type === "addr" ? q.pubkey : null)

/** The kind 5s that would delete `q` (or `ev`, the post found for it), or [] when nobody's would count. */
function deletionFilters(q, ev) {
  const author = deleterOf(q, ev)
  if (!author) return []
  const id = ev?.id ?? q.id
  return [...(id ? [{ kinds: [5], authors: [author], "#e": [id] }] : []),
    ...(q.type === "addr" ? [{ kinds: [5], authors: [author], "#a": [quoteKey(q)] }] : [])]
}

/** Whether one of `evs` is the author's own deletion of `q`: by id, or for an address by one no older than the post. */
export function deletes(evs, q, ev) {
  const author = deleterOf(q, ev), id = ev?.id ?? q.id
  return !!author && evs.some(d => d?.kind === 5 && d.pubkey === author && (d.tags ?? []).some(t =>
    (t[0] === "e" && !!id && t[1] === id) || (t[0] === "a" && q.type === "addr" && t[1] === quoteKey(q) && (!ev || d.created_at >= ev.created_at))))
}

/** Reads `q` with `ask(filter)`. A post its author deleted is { deleted: true }, one that isn't there null. */
async function read(q, ask) {
  const ev = newest((await ask(filterOf(q))).filter(e => e && matches(q, e)))
  const gone = (await Promise.all(deletionFilters(q, ev).map(ask))).flat()
  if (deletes(gone, q, ev) || (ev && isDeleted(ev.id))) return { deleted: true }
  return ev ? { ev } : null
}

const keep = (q, got) => { if (got) found.set(quoteKey(q), got); return got }

/** Whether the vault may be read for `q`. A naddr can carry any kind, and Haven answers a read of an author's relay
 *  lists (10002, 10050) by asking other relays for them: only a real address kind is looked up there. */
const vaultReads = q => q.type !== "addr" || (q.kind >= 30000 && q.kind < 40000)

/** The post when this browser already has it: this page, or your vault. Asks no relay. */
export async function localRef(q, { vault = quoteSource()?.vault } = {}) {
  const held = heldRef(q)
  if (held) return held.ev && isDeleted(held.ev.id) ? keep(q, { deleted: true }) : held
  if (!vaultReads(q)) vault = null
  const ask = async f => (await Promise.all([vault?.feed, vault?.outbox].map(r => (r ? r.query(f).catch(() => []) : [])))).flat()
  const got = await read(q, ask)
  if (got) return keep(q, got)
  const seen = getQuote(quoteKey(q)) ?? (q.type === "note" && vault ? await repostedNote(vault, q.id).catch(() => null) : null)
  return seen && matches(q, seen) ? keep(q, isDeleted(seen.id) ? { deleted: true } : { ev: seen }) : null
}

const relayAsk = (urls, query) => async f => (urls.length ? (await Promise.resolve(query(urls, f, { maxWait: MAX_WAIT_MS })).catch(() => [])).map(verifiedCopy).filter(Boolean) : [])
const poolQuery = (r, f, o) => pool.querySync(r, f, o)

/** "Tap to load": your own relays, and only those. -> { ev } | { deleted: true } | null (not on them) */
export async function loadRef(q, { relays = ownRelays(), query = poolQuery } = {}) {
  return keep(q, await read(q, relayAsk(relays, query)))
}

/** Who the link says wrote it: what "Look on the author's relays" needs. */
export const refAuthor = q => (q.type === "addr" ? q.pubkey : q.author ?? null)

/** "Look on the author's relays": the relays the author's own relay list names. -> as loadRef */
export async function loadRefFromAuthor(q, { vault = quoteSource()?.vault, relays = ownRelays(), query = poolQuery, outboxes } = {}) {
  const urls = await authorOutboxRelays(refAuthor(q), { vault: vaultReads(q) ? vault : null, relays, query, ...(outboxes ? { outboxes } : {}) }, relays)
  if (!urls.length) return null
  const ev = await askInBatches(urls, filterOf(q), e => matches(q, e), { query, pick: newest })
  const gone = (await Promise.all(deletionFilters(q, ev).map(relayAsk(urls, query)))).flat()
  return keep(q, deletes(gone, q, ev) ? { deleted: true } : ev ? { ev } : null)
}
