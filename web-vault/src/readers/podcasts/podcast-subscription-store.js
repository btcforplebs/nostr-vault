// The open account's podcast subscriptions (Audio plan B6; iPhone PodcastSubscriptionStore.swift, Android
// PodcastSubscriptionStore.kt): one NIP-51 kind 10054. Private by default: the shows sit NIP-44-encrypted to the
// account's own key in `content`, so only its sign-ins can read them. "Share my shows" (off by default, Logen
// 2026-12-01, call C) moves them into public `url` / `p` tags other apps and B5's discovery read.
//
// Every write reads the newest list first and is built on it (list-edit.js publishList refuses to sign over a newer
// copy), so a show added on another device stays. A write never goes out when the private part of that list can't be
// opened here: it would replace shows it couldn't see. A read-only sign-in reads, never writes.
import { decrypterFor } from "../../net/blocks.js"
import { latestList, publishList } from "../../net/list-edit.js"
import { editList, emptyList, isEmptyList, isShared, privateTagListOf, privateTagsOf, publicTagsOf, readList, SUBSCRIPTIONS_KIND } from "./podcast-subscriptions.js"

const FRESH_MS = 5 * 60_000
const SHARE_KEY = "nv-podcast-share."

// { pubkey, event, list, shared, unreadable, saving, at }
const blank = pubkey => ({ pubkey, event: null, list: emptyList(), shared: shareWhenEmpty(pubkey), unreadable: false, saving: false, at: 0 })
let state = blank(null)
let loading = null
const listeners = new Set()
export const onSubscriptions = cb => { listeners.add(cb); return () => listeners.delete(cb) }
export const subscriptionsState = () => state
const set = patch => { state = { ...state, ...patch }; for (const cb of listeners) cb(state) }

/** The share choice this browser made for an account whose list is empty. */
export function shareWhenEmpty(pubkey, storage = globalThis.localStorage) {
  if (!pubkey) return false
  try { return storage?.getItem(SHARE_KEY + pubkey) === "1" } catch { return false }
}
function rememberShare(pubkey, on, storage = globalThis.localStorage) {
  try { storage?.setItem(SHARE_KEY + pubkey, on ? "1" : "0") } catch {}
}

/** Whether this sign-in may change the list now. */
export const canEditSubscriptions = (ctx, s = state) => !!ctx?.signer && !ctx.signer.readOnly && !s.unreadable && s.pubkey === ctx?.session?.pubkey

/** The private part as tags: [] when there is none, null when it can't be opened or isn't a tag array. */
export async function openPrivate(ctx, event) {
  if (!event?.content) return []
  const opener = await decrypterFor(ctx.session, { signer: ctx.signer }).catch(() => null)
  if (!opener?.decrypt) return null
  try { return privateTagsOf(await opener.decrypt(event.content)) } catch { return null }
}

async function open(ctx, event) {
  const priv = await openPrivate(ctx, event)
  const list = readList(event?.tags ?? [], priv)
  return { event: event ?? null, list, unreadable: priv === null, shared: isShared(list, shareWhenEmpty(ctx.session.pubkey)) }
}

/** Reads the newest list when it's older than five minutes or the account changed (`force` always). -> state */
export function loadSubscriptions(ctx, { force = false, latest = latestList } = {}) {
  const me = ctx?.session?.pubkey
  if (!me) { state = blank(null); return Promise.resolve(state) }
  if (state.pubkey !== me) { state = blank(me); loading = null }
  if (loading) return loading
  if (!force && state.at && Date.now() - state.at < FRESH_MS) return Promise.resolve(state)
  const run = latest(ctx, SUBSCRIPTIONS_KIND).then(async r => {
    const ev = r?.event && r.event.pubkey === me && r.event.kind === SUBSCRIPTIONS_KIND ? r.event : null
    const opened = await open(ctx, ev)
    if (state.pubkey !== me) return state
    // A copy older than the one held (a save from this page landed first) never replaces it.
    if (ev ? !state.event || ev.created_at >= state.event.created_at : !state.event) set({ ...opened, at: Date.now() })
    else set({ at: Date.now() })
    return state
  }).catch(() => state).finally(() => { if (loading === run) loading = null })
  loading = run
  return run
}

export const subscribe = (ctx, sub, opts) => change(ctx, { add: sub }, opts)
export const unsubscribe = (ctx, sub, opts) => change(ctx, { remove: sub }, opts)

/** "Share my shows". With an empty list only the choice is remembered; nothing is published. */
export function setShared(ctx, on, opts) {
  const me = ctx?.session?.pubkey
  if (!me) return Promise.resolve(state)
  rememberShare(me, on)
  if (isEmptyList(state.list)) { set({ shared: !!on }); return Promise.resolve(state) }
  return change(ctx, { share: !!on }, opts)
}

/** Builds the change on the newest list and publishes it. Throws with a message for the user when nothing was saved.
 *  `latest`/`publish` are for tests. -> state */
export async function change(ctx, what, { latest = latestList, publish = publishList } = {}) {
  const me = ctx?.session?.pubkey
  if (!me || ctx.signer?.readOnly) throw new Error("Shows not saved: this sign-in can only read.")
  if (state.saving) throw new Error("Shows not saved: a save is already going.")
  set({ saving: true })
  try {
    const fresh = await latest(ctx, SUBSCRIPTIONS_KIND)
    const base = fresh?.event && fresh.event.pubkey === me ? fresh.event : null
    const basePrivate = await openPrivate(ctx, base)
    if (basePrivate === null) {
      set({ unreadable: true })
      throw new Error("Shows not saved: your private list couldn't be opened here.")
    }
    const tags = base?.tags ?? []
    const edit = editList(tags, basePrivate, what, shareWhenEmpty(me))
    const publicTags = publicTagsOf(edit.list)
    // Nothing to change (removing from no list, adding what's there): publish nothing.
    if (edit.keepContent && JSON.stringify(publicTags) === JSON.stringify(tags)) {
      set({ ...(await open(ctx, base)), at: Date.now() })
      return state
    }
    let content = base?.content ?? ""
    if (!edit.keepContent) {
      const priv = privateTagListOf(edit.list)
      content = priv.length ? await seal(ctx, me, JSON.stringify(priv)) : ""
    }
    const { event } = await publish(ctx, SUBSCRIPTIONS_KIND, publicTags, { previous: base ?? undefined, latest: async () => fresh, content })
    if (state.pubkey === me) set({ event, list: edit.list, shared: edit.shared, unreadable: false, at: Date.now() })
    return state
  } finally {
    set({ saving: false })
  }
}

/** Encrypts to the account's own key, and only a ciphertext this sign-in can open again goes out. */
async function seal(ctx, me, plain) {
  const c = ctx.signer?.crypto
  if (!c?.encrypt) throw new Error("Shows not saved: this sign-in can't encrypt your list.")
  const sealed = await c.encrypt(me, plain).catch(() => "")
  const back = sealed ? await Promise.resolve(c.decrypt?.(me, sealed)).catch(() => null) : null
  if (!sealed || back !== plain) throw new Error("Shows not saved: couldn't encrypt your list.")
  return sealed
}

/** For tests: start over. */
export const forgetSubscriptions = () => { state = blank(null); loading = null }
