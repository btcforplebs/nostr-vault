// Bookmarks (NIP-51 kind 10003; parity N1), as the iPhone keeps them (Services/BookmarkService.swift): public in the
// tags, private in the encrypted content. A tap adds, moves or removes one entry (bookmark-edit.js) and keeps every
// other one. Saving reads the list again first and never signs over a newer copy (list-edit.js publishList).
import { latestList, publishList, refuseUnread } from "./list-edit.js"
import { decrypterFor } from "./blocks.js"
import { inTurn, timedCtx } from "./in-turn.js"
import { entries } from "./bookmark-entries.js"
import { editedBookmarks } from "./bookmark-edit.js"
import { partTags } from "./private-list-part.js"

export const BOOKMARKS_KIND = 10003

// This session's copy: { pubkey, event, privateSet, privateNote }, read once and after each change. `privateNote` says
// why the private part wasn't read, "" when it was. Listeners redraw.
const blank = pubkey => ({ pubkey, event: undefined, privateSet: new Set(), privateNote: "" })
let state = blank(null)
let loading = null
const saving = new Set() // "<pubkey> <entry>" of each change going out
const saved = new Map() // the last list saved here, per account: a relay may not have it yet at the next tap
const listeners = new Set()
export const onBookmarks = cb => { listeners.add(cb); return () => listeners.delete(cb) }
export const bookmarksState = () => state
const changed = () => { for (const cb of listeners) cb() }
/** A change to this entry is going out. */
export const bookmarkSaving = (ctx, entry) => saving.has(`${ctx.session.pubkey} ${entry}`)

async function opened(ctx, event) {
  if (!event?.content?.trim()) return { privateSet: new Set(), privateNote: "" }
  const unread = privateNote => ({ privateSet: new Set(), privateNote })
  const opener = await decrypterFor(ctx.session, { signer: ctx.signer }).catch(() => null)
  if (!opener?.decrypt) return unread(opener?.reason ?? "no way to decrypt")
  try {
    const tags = partTags(await opener.decrypt(event.content.trim()))
    return tags ? { privateSet: new Set(entries(tags)), privateNote: "" } : unread("your signer's answer wasn't a list")
  } catch (e) { return unread(String(e?.message ?? e)) }
}

/** Makes `event` the list shown, with its private part: `held` when a change just opened it, the one shown when it is
 *  the same, else opened now. Nothing when the account shown is another one by then, or a newer list is. */
async function show(ctx, me, event, held = null, checked = true) {
  const priv = held ? { privateSet: new Set(entries(held)), privateNote: "" }
    : state.pubkey === me && state.event && state.event.content === event?.content ? { privateSet: state.privateSet, privateNote: state.privateNote }
    : await opened(ctx, event)
  if (state.pubkey !== me || (event?.created_at ?? 0) < (state.event?.created_at ?? 0)) return
  state = { pubkey: me, event: event ?? null, checked, ...priv }
  changed()
}

/** Reads the newest list (Haven at once, then the relays) and opens its private part. A list the relays couldn't be
 *  asked for is read again each time, so one opened offline fills in later. `retry`: tries again to open one
 *  that couldn't be (the signer was away). -> state */
export async function loadBookmarks(ctx, { latest = latestList, retry = false } = {}) {
  const me = ctx.session.pubkey
  if (state.pubkey !== me) { state = blank(me); loading = null }
  // The signer first, and at once: it may be back while the relays still can't be reached.
  const reopened = retry && state.privateNote ? reopen(ctx, me) : null
  if (state.event === undefined || !state.checked) {
    const run = loading ??= latest(ctx, BOOKMARKS_KIND).then(r => show(ctx, me, r.event ?? state.event, null, !!r.checked || !!r.noneFound)).finally(() => { if (loading === run) loading = null })
    await run
  }
  await reopened
  return state
}

/** Tries again to open the private part of the list shown. */
async function reopen(ctx, me) {
  const { event } = state, priv = await opened(ctx, event)
  if (!priv.privateNote && state.pubkey === me && state.event?.id === event?.id) { state = { ...state, ...priv }; changed() }
}

/**
 * Makes `change` (bookmark-edit.js) to one entry and saves the list, one change at a time (in-turn.js). -> true once
 * the list says so, false for "add" on a private bookmark, which stays private. Throws, with words for the person and
 * nothing published, when the list, its private part or the signer didn't answer as they should.
 */
export async function changeBookmark(ctx, entry, change, opts) {
  const me = ctx.session.pubkey, key = `${me} ${entry}`
  saving.add(key); changed()
  try { return await inTurn(`${BOOKMARKS_KIND}:${me}`, () => save(timedCtx(ctx), me, entry, change, opts)) }
  finally { saving.delete(key); changed() }
}

async function save(ctx, me, entry, change, { latest = latestList, publish = publishList } = {}) {
  let fresh = await latest(ctx, BOOKMARKS_KIND)
  refuseUnread(fresh)
  const mine = saved.get(me)
  if (mine && mine.created_at > (fresh.event?.created_at ?? 0)) fresh = { ...fresh, event: mine }
  const base = fresh.event ?? null
  const opener = await decrypterFor(ctx.session, { signer: ctx.signer }).catch(() => null)
  const edit = await editedBookmarks({ tags: base?.tags ?? [], content: base?.content ?? "" }, entry, change, {
    checkedNotPrivate: state.pubkey === me && !!base && state.event?.id === base.id && !state.privateNote && !state.privateSet.has(entry),
    decrypt: text => opener.decrypt(text),
    encrypt: (text, nip04) => ctx.signer.crypto[nip04 ? "encrypt04" : "encrypt"](me, text),
  })
  if (edit.error) throw new Error(edit.error)
  if (ctx.session.pubkey !== me) throw new Error("the account changed")
  if (!edit.tags) {
    await show(ctx, me, base, edit.held)
    return !edit.alreadyPrivate
  }
  const { event } = await publish(ctx, BOOKMARKS_KIND, edit.tags, { previous: base ?? undefined, latest: async () => fresh, content: edit.content })
  saved.set(me, event)
  if (state.pubkey === null) state = blank(me)
  await show(ctx, me, event, edit.held)
  return true
}
