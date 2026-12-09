// The private part of the account's kind 10009 (NIP-51: the content is a JSON array of tags, NIP-44 encrypted to the
// account itself). A private or closed group goes there instead of the public tags, so the published list doesn't
// show anyone which private groups the account is in. Other clients that read NIP-51 private items see them; ones that
// don't simply don't list them. The edit rules are blocks.js editedEntry's: every other tag, public or private, stays
// as it was, and a change that needs the private part refuses when the signer can't open it.
import { addingEntry, listEntries, removingEntry, tagNames } from "./groups-list.js"
import { groupKey } from "./group-ref.js"

/** NIP-04 ciphertext carries "?iv="; anything else is taken as NIP-44 (blocks.js isNip04). */
const isNip04 = s => /\?iv=/.test(s)

/** The private part's tags. -> { tags } ([] for no content) or { reason } when it can't be opened. */
export async function openPrivateTags(ev, crypto, me) {
  const c = typeof ev?.content === "string" ? ev.content.trim() : ""
  if (!c) return { tags: [] }
  if (!crypto) return { reason: "this sign-in can't open the private part of your groups list" }
  try {
    const tags = JSON.parse(isNip04(c) ? await crypto.decrypt04(me, c) : await crypto.decrypt(me, c))
    if (!Array.isArray(tags)) throw new Error("it isn't a list")
    return { tags: tags.filter(Array.isArray) }
  } catch (e) { return { reason: `the private part of your groups list couldn't be opened (${e?.message ?? e})` } }
}

/** The list's groups: the public tags', then the private part's (when this session can open it), one row per group. */
export async function listEntriesWithPrivate(ev, { crypto, me, opts } = {}) {
  return (await listEntriesRead(ev, { crypto, me, opts })).entries
}

/** listEntriesWithPrivate, saying also whether a private part was there but couldn't be opened (`unopened`). */
export async function listEntriesRead(ev, { crypto, me, opts } = {}) {
  const priv = await openPrivateTags(ev, crypto, me)
  return { entries: listEntries([...(ev?.tags ?? []), ...(priv.tags ?? [])], opts), unopened: !!priv.reason }
}

/**
 * The rows to keep when a list's private part couldn't be opened (a bunker not connected yet, a failed decrypt): its
 * public entries plus the groups held before that weren't public then, which came from the private part. Without this
 * the private groups would drop off the rows, and a pending leave of one would be taken as done, until the next read
 * that opens it. `before`: the entries held so far; `beforeTags`: the public tags of the list they came from (null when
 * unknown: then every earlier group missing from the new public tags is kept).
 */
export function keepUnopenedPrivate(entries, before, beforeTags, opts) {
  const key = e => groupKey(e.ref)
  const have = new Set(entries.map(key))
  const wasPublic = beforeTags ? new Set(listEntries(beforeTags, opts).map(key)) : null
  return [...entries, ...(before ?? []).filter(e => !have.has(key(e)) && !wasPublic?.has(key(e)))]
}

/**
 * The new list's { tags, content } after `joins` and `leaves`. A join of a group `hidden(ref)` says is private or
 * closed goes into the private part (and any public tag for it comes out); any other join goes in the public tags. A
 * leave comes out of both. A group already in the public tags that `hidden` now says is private moves into the
 * private part. The private part is opened, and re-encrypted, only when one of those touches it. A join or move that
 * needs it refuses (throws) when this session can't open or encrypt it: never published in the open instead.
 */
export async function editGroupList(base, { joins = [], leaves = [], hidden = () => false, crypto, me }) {
  let tags = (base?.tags ?? []).map(t => t.slice())
  let content = base?.content ?? ""
  const moved = listEntries(tags).filter(e => hidden(e.ref))
  const hiddenJoins = joins.filter(e => hidden(e.ref))
  const needsPrivate = hiddenJoins.length || moved.length || (content.trim() && leaves.some(r => !tags.some(t => tagNames(t, r))))
  for (const e of joins) if (!hidden(e.ref)) tags = addingEntry(e, tags)
  for (const r of leaves) tags = removingEntry(r, tags)
  if (!needsPrivate) return { tags, content }
  const priv = await openPrivateTags(base, crypto, me)
  // Only leaves, and a private part this session can't open: it couldn't have shown a group from there either, so the
  // public change goes ahead and the private part stays as it was.
  if (priv.reason && !hiddenJoins.length && !moved.length) return { tags, content }
  if (priv.reason || !crypto?.encrypt) throw new Error(`Not saved: ${priv.reason ?? "this sign-in can't encrypt"}.`)
  let ptags = priv.tags.map(t => t.slice())
  for (const e of [...moved, ...hiddenJoins]) {
    tags = removingEntry(e.ref, tags)
    ptags = addingEntry({ ref: e.ref, name: e.name ?? null }, ptags)
  }
  for (const r of leaves) ptags = removingEntry(r, ptags)
  if (JSON.stringify(ptags) !== JSON.stringify(priv.tags)) content = await crypto.encrypt(me, JSON.stringify(ptags))
  return { tags, content }
}

/**
 * Whether `ref` goes in the 10009's encrypted part: its 39000 (`info`) when there is one; else what a create asked
 * for (`intent`, true/false/undefined); else a new join (not in the public tags `publishedTags`) waits in the encrypted
 * part, so a private group's name is never published in the open before its relay says what it is, and a group
 * already public stays public.
 */
export function groupHidden(ref, info, intent, publishedTags) {
  if (info) return !!(info.isPrivate || info.isClosed)
  if (intent !== undefined) return !!intent
  return !(publishedTags ?? []).some(t => tagNames(t, ref))
}
