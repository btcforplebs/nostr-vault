// The account's kind 10009 (NIP-51 "simple groups": `["group", id, relay, name?]` tags) and this browser's copy of its
// group rows (groups rebuild W1). The 10009 is the source of truth for the Groups section, so a group joined in
// another client shows up here with no action. Joins and leaves made here are kept per account until the published
// list has them. Apple twins: Models/Groups/GroupList10009.swift, Services/Groups/GroupListStore.swift (A1, A4).
// W3 adds the write (one tag added or removed on the raw list read this session; never after a failed read).
import { GROUP_KINDS, groupKey, groupRef } from "./group-ref.js"
import { ListNotSaved, publishList } from "./list-edit.js"
import { editGroupList } from "./groups-list-private.js"

/** The newest of several copies, by NIP-01's replaceable rule: later created_at wins, a tie goes to the lower id.
 *  Copies by another author or of another kind are ignored. */
export function newestList(events, author) {
  const me = String(author ?? "").toLowerCase()
  let best = null
  for (const e of events ?? []) {
    if (e?.kind !== GROUP_KINDS.simpleGroupsList || e.pubkey !== me) continue
    if (!best || e.created_at > best.created_at || (e.created_at === best.created_at && e.id < best.id)) best = e
  }
  return best
}

/** The groups a list's tags name, in order: [{ ref, name }]. A tag that doesn't parse (a .fips relay, a bad id) is
 *  skipped, as is a second tag for the same group: one bad entry from another client must not hide the rest. */
export function listEntries(tags, opts) {
  const seen = new Set(), out = []
  for (const t of tags ?? []) {
    if (!Array.isArray(t) || t.length < 3 || t[0] !== "group") continue
    const { ref } = groupRef(t[2], t[1], opts)
    if (!ref || seen.has(groupKey(ref))) continue
    seen.add(groupKey(ref))
    const name = typeof t[3] === "string" ? t[3].trim() : ""
    out.push({ ref, name: name || null })
  }
  return out
}

/** `["group", id, relay, name?]` for each entry, in order. */
export const entryTags = entries => entries.map(e => ["group", e.ref.id, e.ref.relay, ...(e.name ? [e.name] : [])])

/** Whether `tag` is a `group` entry for `ref`: relays compared after normalising, the raw string as a fallback. */
export function tagNames(tag, ref) {
  if (!Array.isArray(tag) || tag.length < 3 || tag[0] !== "group" || tag[1] !== ref.id) return false
  if (tag[2] === ref.relay) return true
  const other = groupRef(tag[2], tag[1], { allowLoopback: true }).ref
  return !!other && groupKey(other) === groupKey(ref)
}

/** `tags` with `entry` added at the end, unchanged when it is there; every other tag kept as it was, in order. */
export const addingEntry = (entry, tags) => (tags.some(t => tagNames(t, entry.ref)) ? tags : [...tags, ...entryTags([entry])])
/** `tags` without any `group` entry for `ref`; every other tag kept as it was. */
export const removingEntry = (ref, tags) => tags.filter(t => !tagNames(t, ref))

/** The rows: the published list without the groups left here, then groups joined here it doesn't have yet. */
export function mergedEntries(remote, joins, leaves) {
  const gone = new Set([...(leaves ?? [])].map(groupKey)), seen = new Set(), out = []
  for (const e of [...remote, ...joins]) {
    const k = groupKey(e.ref)
    if (gone.has(k) || seen.has(k)) continue
    seen.add(k)
    out.push(e)
  }
  return out
}

// ---- This browser's copy, per account (localStorage; a few short tags, no messages) ----

const KEY = pk => `nv-groups-v1:${pk}`
const blank = () => ({ shownTags: [], remoteTags: [], joinTags: [], leaves: [], remoteRead: false })

/** The saved copy for `pk`. `opts` (allowLoopback) is how its tags are read back. */
export function loadGroupStore(pk, opts, storage = globalThis.localStorage) {
  let s = blank()
  try { if (pk) s = { ...s, ...JSON.parse(storage?.getItem(KEY(pk)) ?? "null") } } catch {}
  return groupStore(s, opts)
}

export function saveGroupStore(pk, store, storage = globalThis.localStorage) {
  if (!pk) return
  const { shownTags, remoteTags, joinTags, leaves, remoteRead } = store.data
  try { storage?.setItem(KEY(pk), JSON.stringify({ shownTags, remoteTags, joinTags, leaves, remoteRead })) } catch {}
}

/** The store's rules (GroupListStore.swift): what shows, and how a read, a join and a leave change it. */
export function groupStore(data, opts) {
  const d = { ...blank(), ...data }
  const read = tags => listEntries(tags, opts)
  const leaveRefs = () => d.leaves.map(l => groupRef(l.relay, l.id, opts).ref).filter(Boolean)
  return {
    data: d,
    get remote() { return read(d.remoteTags) },
    get joins() { return read(d.joinTags) },
    get leaves() { return leaveRefs() },
    /** The published list was read: a join it has, or a leave it dropped, is done. */
    setRemote(entries) {
      d.remoteTags = entryTags(entries)
      d.remoteRead = true
      const have = new Set(entries.map(e => groupKey(e.ref)))
      d.joinTags = entryTags(read(d.joinTags).filter(e => !have.has(groupKey(e.ref))))
      d.leaves = leaveRefs().filter(r => have.has(groupKey(r)))
    },
    /** The published list (or, before one was ever read, the rows last shown) with this browser's joins and leaves on top. */
    get shown() { return mergedEntries(d.remoteRead ? read(d.remoteTags) : read(d.shownTags), read(d.joinTags), leaveRefs()) },
    setShown(entries) { d.shownTags = entryTags(entries) },
    joined(entry) {
      const k = groupKey(entry.ref)
      d.leaves = leaveRefs().filter(r => groupKey(r) !== k)
      if (!read(d.joinTags).some(e => groupKey(e.ref) === k)) d.joinTags = [...d.joinTags, ...entryTags([entry])]
    },
    left(ref) {
      const k = groupKey(ref)
      d.joinTags = entryTags(read(d.joinTags).filter(e => groupKey(e.ref) !== k))
      if (!leaveRefs().some(r => groupKey(r) === k)) d.leaves = [...leaveRefs(), ref]
    },
  }
}

const sameTags = (a, b) => JSON.stringify(a ?? []) === JSON.stringify(b ?? [])
const writing = new Map() // account -> the write running for it (one at a time, so two never sign from one copy)

/**
 * Writes this browser's joins and leaves into the account's 10009 (W3, Logen Q1 = yes; Apple GroupService+List.swift
 * A4), so other clients and the account's other devices see them. -> the event written (or `published` when it already
 * has them), or null when nothing was written. A failed write keeps the joins and leaves (the rows still show them); the
 * next list read tries again.
 *
 * Tron #2940 SHOULD 2: never without the list read this session (`checked`: latestList had the relays' answer), and
 * only by editing that copy's raw tags, one `group` tag added per join and removed per leave. Every other tag (another
 * client's entries, ones this app can't open, `r` tags) and the content stay exactly as they were. publishList reads
 * the list again right before signing and refuses when the relays don't answer; when another app saved since, the
 * same edits are made once more on that newer copy, never signed over it.
 * A private or closed group (`hidden(ref)`) goes into the list's encrypted part, not its public tags
 * (groups-list-private.js).
 * `publish` is for tests.
 */
export function writeGroupList({ ctx, me, published, checked, store, hidden = () => false, publish = publishList } = {}) {
  if (!checked || !me || !store || !ctx?.signer || ctx.signer.readOnly || ctx.session?.method === "readonly" || ctx.session?.pubkey !== me)
    return Promise.resolve(null)
  const joins = store.joins, leaves = store.leaves
  const toMove = listEntries(published?.tags).some(e => hidden(e.ref))
  if (!joins.length && !leaves.length && !toMove) return Promise.resolve(null)
  const run = (writing.get(me) ?? Promise.resolve()).catch(() => {}).then(async () => {
    let base = published ?? null
    for (let tries = 0; tries < 2; tries++) {
      const { tags, content } = await editGroupList(base, { joins, leaves, hidden, crypto: ctx.signer.crypto, me })
      if (sameTags(tags, base?.tags) && content === (base?.content ?? "")) return base
      try {
        return (await publish(ctx, GROUP_KINDS.simpleGroupsList, tags, { previous: base ?? undefined, content })).event ?? null
      } catch (e) {
        // A newer copy from another app (its own relays answered): the edits again on top of it, once.
        if (e instanceof ListNotSaved && e.checked && e.latest?.pubkey === me && e.latest.id !== base?.id && !tries) { base = e.latest; continue }
        throw e
      }
    }
    return null
  })
  writing.set(me, run)
  run.finally(() => { if (writing.get(me) === run) writing.delete(me) }).catch(() => {})
  return run
}
