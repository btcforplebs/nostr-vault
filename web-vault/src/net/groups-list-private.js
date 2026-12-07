// The private part of the account's kind 10009 (NIP-51: the content is a JSON array of tags, NIP-44 encrypted to the
// account itself). A private or closed group goes there instead of the public tags, so the published list doesn't
// show anyone which private groups the account is in. Other clients that read NIP-51 private items see them; ones that
// don't simply don't list them. The edit rules are blocks.js editedEntry's: every other tag, public or private, stays
// as it was, and a change that needs the private part refuses when the signer can't open it.
import { addingEntry, listEntries, removingEntry, tagNames } from "./groups-list.js"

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
  const priv = await openPrivateTags(ev, crypto, me)
  return listEntries([...(ev?.tags ?? []), ...(priv.tags ?? [])], opts)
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
