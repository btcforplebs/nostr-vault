// Extra relays: a message that sits only on a relay the inbox doesn't read never arrives, so a few more are asked, for
// messages only, when the app opens or comes back on screen, and then left (Logen 2026-12-27; the rule every platform
// shares is PLANS/NV_EXTRA_RELAYS_RULE_2026_12_27.md, and haven-go/extra_relays.go is the engine's version). On a box
// the box's engine does it.
//
// Haven runs here for the account in use only, so that account is the one checked; another is checked when it is opened.
// Which relays: its own lists (10050, 10002 read, 10002 write) less what the inbox reads, then the well-known ones if the
// person switched them on (dm-extra-switch.js). Never one that any account on this browser has on Never Connect.
import { canDecrypt, loadAccounts } from "../session.js"
import { DEFAULT_RELAYS, isDead, pool, uniq } from "./pool.js"
import { neverConnectUrls, readKept } from "./never-connect.js"
import { isPublicRelayUrl, normalizedHost } from "./public-relay.js"
import { askRelay } from "./relay-ask.js"
import { relayKey } from "./own-relays.js"
import { inboxRelays } from "./dm-inbox-relays.js"
import { chatStore, foundExtra, getMessages, stillOpening } from "./dms.js"
import { wroteIn } from "./dm-trust.js"
import { extraDms } from "./dm-extra-kept.js"
import { extraState, hasNoList, noteInboxReadTo, setNoList, SKIP_DEAD, SKIP_SIGN_IN } from "./dm-extra-state.js"
import { getBlocks } from "./blocks.js"
import { onWellKnown, WELL_KNOWN, wellKnownOn } from "./dm-extra-switch.js"
import { KINDS, readExtraRelay } from "./dm-extra-read.js"
import { keptStore } from "./vault-other-accounts.js"

export const PER_ACCOUNT = 6
/** A relay read to the end isn't asked again for this long, in seconds. */
export const EVERY = 3600
const AHEAD = 600 // Haven's stores refuse a message dated further ahead

const hostOf = url => { try { return normalizedHost(new URL(url).hostname) } catch { return "" } }
const newest = (evs, kind, pubkey) => (evs ?? []).filter(e => e?.kind === kind && e.pubkey === pubkey).sort((a, b) => b.created_at - a.created_at)[0]
const tagged = (ev, name, ok = () => true) => (ev?.tags ?? []).filter(t => t[0] === name && typeof t[1] === "string" && ok(t[2])).map(t => t[1])

/** Every relay an account publishes: its message relays, then where it reads, then where it writes. The dead ones too:
 *  the inbox skips those, so a message there would never come. */
export const listedRelays = (inbox, relays) => [...tagged(inbox, "relay"), ...tagged(relays, "r", m => m !== "write"), ...tagged(relays, "r", m => m === "write")]

/** -> [{ url, own }], best first, at most PER_ACCOUNT. `reading`: what the inbox reads already. `never`: hosts. */
export function pickExtra({ own, wellKnown = [], reading = [], never = new Set(), skipped = () => false, onHold = () => false, here = "" }) {
  const taken = new Set(reading.filter(u => !isDead(u)).map(relayKey)), out = []
  const add = (list, mine) => {
    for (const raw of list) {
      const url = relayKey(raw), host = hostOf(url)
      if (out.length === PER_ACCOUNT || !url || !isPublicRelayUrl(url) || host === here || taken.has(url) || never.has(host) || skipped(url) || onHold(url)) continue
      taken.add(url); out.push({ url, own: mine })
    }
  }
  add(own, true); add(wellKnown, false)
  return out
}

/**
 * The hosts on any account's Never Connect list: one list for the whole browser. Each account's own copy here first, else
 * the relays that hold lists are asked. null when it can't be told whether one of them has a list: then nobody is asked.
 */
export async function neverHosts(ctx, { accounts = loadAccounts().map(a => a.pubkey), own, storeOf = pk => keptStore(pk, "outbox"), ask = askRelay, now, signal }) {
  const me = ctx.session.pubkey, hosts = new Set()
  const add = urls => { for (const u of urls) { const h = hostOf(u); if (h) hosts.add(h) } }
  const known = await Promise.all(uniq([me, ...accounts]).map(async pk => {
    add(readKept(pk))
    const evs = pk === me ? own : await storeOf(pk).query({ kinds: [10006], authors: [pk] }).catch(() => [])
    const ev = newest(evs, 10006, pk)
    if (ev) { add(neverConnectUrls(ev)); return true }
    if (hasNoList(pk, now)) return true
    const seeds = uniq([...DEFAULT_RELAYS, ...(pk === me ? tagged(newest(own, 10002, me), "r", m => m !== "read").filter(u => isPublicRelayUrl(u) && !isDead(u)) : [])])
    const answers = await Promise.allSettled(seeds.map(url => ask(url, { kinds: [10006], authors: [pk], limit: 1 }, { maxWait: 6000, quickConnect: false })))
    if (signal?.aborted) return false
    const found = newest(answers.flatMap(a => a.value ?? a.reason?.events ?? []), 10006, pk)
    if (found) add(neverConnectUrls(found))
    else if (answers.every(a => a.status === "fulfilled")) setNoList(pk, now)
    return !!found || answers.some(a => a.status === "fulfilled")
  }))
  return known.every(Boolean) ? hosts : null
}

const bytes = s => new TextEncoder().encode(s).length
const tooLong = s => typeof s === "string" && s.length > 21_845 && bytes(s) > 65_535 // at most 3 bytes a UTF-16 unit
/** Haven's stores refuse it however often it comes. One dated ahead still comes once its time has: later asks include it. */
export const neverStored = (ev, now) => ev.created_at > now + AHEAD || tooLong(ev.content) || ev.tags.length > 65_535 || ev.tags.some(t => t.length > 255 || t.some(tooLong))
/** Haven's answer to a wrap: kept, or refused for good (deleted before, not a chat message). Anything else may pass. */
const settled = r => !!r?.ok || /^(?:blocked|duplicate|invalid):/.test(r?.message ?? "")

/** Keeps a page's messages: wraps in Haven's /chat, old-style ones beside it (dm-extra-kept.js), then shows them.
 *  -> whether every one is kept or settled. After one that failed, the rest is still tried. */
export async function keepMessages(events, { chat, kept, trusted, sure, show, now }) {
  const good = events.filter(ev => !neverStored(ev, now))
  const wraps = good.filter(ev => ev.kind === 1059), old = good.filter(ev => ev.kind === 4), here = []
  let all = true
  for (const ev of wraps) {
    const r = await chat.event(ev).catch(() => null)
    if (r?.ok) here.push(ev)
    if (!settled(r)) all = false
  }
  if (old.length) try { await kept.add(old, { trusted, sure, now }); here.push(...old) } catch { all = false }
  if (here.length) show(here)
  return all
}

/** Whose old-style messages are never dropped, as the inbox has it: your network, and anyone you wrote to, blocked people
 *  never. `sure`: false while some messages aren't open yet, as one of them may be yours to that person. */
export function whoToKeep(me, { trusted, blocked, written = new Set(), messages = getMessages(), opening = stillOpening() }) {
  const mine = messages.pubkey === me, wrote = mine ? wroteIn(messages.messages, me) : new Set()
  return { sure: mine && messages.loaded && !opening && !messages.more && !messages.trouble, trusted: pk => pk === me || (!blocked.has(pk) && (trusted.has(pk) || written.has(pk) || wrote.has(pk))) }
}

let rest = { me: null, until: 0, known: false } // nothing is due before this

/**
 * One check: every relay that is due, all at once, each over a connection of its own. The inbox never waits for it.
 * `trusted`: whose old-style messages are always kept. `signal`: the page left the screen. -> { asked, failed }
 */
export async function checkExtraRelays(ctx, { signal, trusted = new Set(), storage = globalThis.localStorage, clock = Date.now, locks = globalThis.navigator?.locks, ...deps } = {}) {
  const me = ctx.session?.pubkey, none = { asked: [], failed: [] }
  if (!me || !canDecrypt(ctx.session) || ctx.signer?.readOnly || globalThis.navigator?.onLine === false) return none
  const run = () => check(ctx, me, { signal, trusted, storage, now: () => Math.floor(clock() / 1000), ...deps })
  // Two tabs: one of them checks, and the other finds nothing due.
  return locks?.request ? locks.request(`nv-extra-relays:${me}`, { ifAvailable: true }, lock => (lock ? run() : none)) : run()
}

async function check(ctx, me, { signal, trusted, storage, now, read = readExtraRelay, inbox = inboxRelays, ask, accounts, storeOf, chat, kept, show = evs => foundExtra(ctx, evs), wellKnown = WELL_KNOWN, here = normalizedHost(globalThis.location?.hostname) }) {
  const none = { asked: [], failed: [] }
  const known = wellKnownOn(storage)
  if (rest.me === me && now() < rest.until && now() >= rest.until - EVERY && (rest.known || !known)) return none
  const own = await ctx.vault.outbox.query({ kinds: [10002, 10006, 10050], authors: [me] }).catch(() => null)
  if (!own) return none
  const never = await neverHosts(ctx, { accounts, own, storeOf, ask, now: now(), signal })
  if (!never || signal?.aborted) return none
  // As the inbox picks them: its answer also has the 10050, which Haven may not hold.
  const reading = await inbox(ctx).catch(() => null)
  if (!reading || signal?.aborted) return none
  const state = extraState(me, storage)
  const blocked = url => never.has(hostOf(url)) || pool.neverConnect(url)
  const picked = pickExtra({
    own: [...reading.filter(isDead), ...listedRelays(newest(own, 10050, me), newest(own, 10002, me))], wellKnown: wellKnownOn(storage) ? wellKnown : [], reading, never, here,
    skipped: url => state.skipped(url, now()), onHold: url => pool.neverConnect(url) || pool.coolingDown(`${url}/`) || pool.coolingDown(url) || pool.budget.left(url)?.day <= 0,
  })
  const readAt = url => Math.min(...KINDS.map(kind => state.read(url, kind).at)) // 0: one of them wasn't read to the end yet
  const asks = picked.filter(({ url }) => { const age = now() - readAt(url); return age < 0 || age >= EVERY })
  // Switched off, what is asked of the well-known relays ends at once; what is asked of the person's own goes on.
  const off = new AbortController(), both = new AbortController()
  const leave = () => both.abort(), stop = () => { off.abort(); both.abort() }
  const offSwitch = onWellKnown(on => { if (!on) stop() })
  signal?.addEventListener("abort", leave)
  if (signal?.aborted) leave()
  if (!wellKnownOn(storage)) stop()
  const blocks = getBlocks(), blockedPeople = blocks.pubkey === me ? blocks.blocked : new Set()
  const store = { chat: chat ?? chatStore(ctx.vault), kept: kept ?? extraDms(me), show }
  const written = new Set((asks.length ? await ctx.vault.outbox.query({ kinds: [4], authors: [me] }).catch(() => []) : []).filter(e => e.kind === 4 && e.pubkey === me).flatMap(e => tagged(e, "p")))
  const failed = []
  let cut = 0
  if (asks.length) {
    // `store.chat` may hold wraps of these relays after this; what it has now came from the inbox.
    const last = await store.chat.query({ kinds: [1059], "#p": [me], limit: 1 }).catch(() => null)
    if (!last) { offSwitch(); signal?.removeEventListener("abort", leave); return none }
    noteInboxReadTo(me, last[0]?.created_at, storage)
  }
  try {
    await Promise.all(asks.map(async ({ url, own: mine }) => {
      try {
        await read(url, me, {
          signal: mine ? signal : both.signal, marks: Object.fromEntries(KINDS.map(kind => [kind, state.read(url, kind)])), setMark: (kind, m) => state.setRead(url, kind, m),
          mayAsk: () => !blocked(url) && (mine || wellKnownOn(storage)) && pool.budget.take(url),
          save: evs => keepMessages(evs, { ...store, ...whoToKeep(me, { trusted, blocked: blockedPeople, written }), now: now() }),
        })
      } catch (e) {
        if (e?.why === "stopped") cut++
        else failed.push({ url, why: e?.why ?? "relay" })
      }
    }))
  } finally { offSwitch(); signal?.removeEventListener("abort", leave) }
  if (signal?.aborted) return { asked: asks.map(a => a.url), failed }
  for (const { url, why } of failed) {
    if (why === "sign-in") state.skip(url, now() + SKIP_SIGN_IN)
    // When every relay failed it may be this device that is offline. One this browser couldn't keep isn't the relay's doing.
    else if (why === "relay" && failed.length < asks.length - cut) state.skip(url, now() + SKIP_DEAD)
  }
  if (!failed.length && !cut) rest = { me, until: Math.min(now(), ...picked.map(p => readAt(p.url))) + EVERY, known: known && !off.signal.aborted }
  return { asked: asks.map(a => a.url), failed }
}
/** Tests: nothing was checked yet. */
export const forgetRest = () => { rest = { me: null, until: 0, known: false } }
