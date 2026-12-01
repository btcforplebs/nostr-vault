// Calls: the network side of the call machine. Listens for kind 21059 call wraps addressed to the user on their DM
// inbox relays (the same relays Messages reads, NIP-42 answered the same way: dm-read-auth.js), opens each with the
// user's signer and hands it to the machine; sends the machine's signals wrapped to the other person's DM relays
// (dms.js cachedDmRelays + dmSendRelays: their 10050, else 10002 read, 3 relays) and, for "answered/declined
// elsewhere", a copy to the user's own.
//
// Anyone can send a wrap to anyone, and each one costs a signer decrypt (through a bunker, a relay round trip and maybe
// a prompt), so opening is capped per minute; a wrap past the cap is dropped (a call signal older than the stale
// cut-off is useless anyway).
import { pool, DEFAULT_RELAYS, uniq } from "../pool.js"
import { authFor, cachedDmRelays, cryptoFor, dmSendRelays, extraRelays } from "../dms.js"
import { authedSubscribe, AUTH_WAIT, LIVE_RETRY } from "../dm-read-auth.js"
import { WRAP_KIND, signSignal, signalTemplate, unwrapSignal, wrapSignal } from "./nipac.js"
import { createCallMachine } from "./call-machine.js"
import { callSettings } from "./call-settings.js"

/** Call wraps opened per minute: a bunker asks its relay for each. */
export const OPEN_PER_MINUTE = { nip46: 20, other: 120 }
const PUBLISH_WAIT = { nip46: 20_000, other: 8000 }

const lookupFor = ctx => uniq([...(ctx.account?.relays?.read ?? []), ...(ctx.account?.relays?.write ?? []), ...DEFAULT_RELAYS])
const readSigning = ctx => ({ sign: (url, template) => authFor(ctx, url)(template), who: ctx.session?.pubkey, authWait: ctx.session?.method === "nip46" ? AUTH_WAIT.nip46 : AUTH_WAIT.other, button: ctx.session?.method === "nip46" })

/**
 * Publish one signed signal to `peer`: wrapped for them, to their DM relays. -> resolves once one relay took it,
 * rejects when none did. `publish`, `relaysOf` are for tests.
 */
export async function deliver(ctx, signed, peer, { publish = (urls, ev, opts) => pool.publish(urls, ev, opts), relaysOf, wait } = {}) {
  const me = ctx.session.pubkey
  const urls = peer === me
    ? uniq([...dmSendRelays(await relaysOf(me), { keepLocal: true }), ...extraRelays()])
    : dmSendRelays(await relaysOf(peer))
  if (!urls.length) throw new Error("no relays")
  const wrap = wrapSignal(signed, peer)
  const ms = wait ?? (ctx.session.method === "nip46" ? PUBLISH_WAIT.nip46 : PUBLISH_WAIT.other)
  const timers = []
  const each = urls.map(url => Promise.race([
    Promise.resolve(publish([url], wrap, { onauth: authFor(ctx, url) })[0]),
    new Promise((_, reject) => timers.push(setTimeout(() => reject(new Error("relay didn't answer")), ms))),
  ]))
  try { await Promise.any(each) } finally { timers.forEach(clearTimeout) }
  return wrap
}

/** The machine's `send`: sign the signal once, deliver it to the peer and, with `self`, also to the user. */
export function senderFor(ctx, opts = {}) {
  const relaysOf = opts.relaysOf ?? (pk => cachedDmRelays(pk, lookupFor(ctx), { fallback: ctx.account?.relays?.write ?? DEFAULT_RELAYS }))
  return async (type, { to, callId, content, callType, self }) => {
    const me = ctx.session.pubkey
    const signed = await signSignal(ctx.signer, me, signalTemplate(type, { to, callId, content, callType }))
    const theirs = deliver(ctx, signed, to, { ...opts, relaysOf })
    if (self && to !== me) deliver(ctx, signed, me, { ...opts, relaysOf }).catch(() => {})
    return theirs
  }
}

/**
 * Start calls for this session: the machine plus its live subscription on `relays` (the user's DM inbox relays).
 * `ctx` is read live through `getCtx` (follows and blocks change). -> { machine, stop() }
 * `subscribe`, `crypto`, `send`, `clock` are for tests.
 */
export function startCalls(getCtx, relays, { hooks = {}, isBlocked = () => false, settings = callSettings, crypto, send, clock = () => Date.now(), timers,
  subscribe = (ctx, r, f, o) => authedSubscribe(pool, r, f, { ...o, ...readSigning(ctx), retry: LIVE_RETRY }) } = {}) {
  const ctx = getCtx()
  const me = ctx.session?.pubkey
  const c = crypto ?? cryptoFor(ctx.session, { signer: ctx.signer })
  const machine = createCallMachine({
    me,
    send: send ?? senderFor({ get session() { return getCtx().session }, get signer() { return getCtx().signer }, get account() { return getCtx().account } }),
    isFollowed: pk => (getCtx().account?.follows ?? []).includes(pk),
    isBlocked,
    settings,
    clock,
    ...(timers ? { timers } : {}),
    hooks,
  })
  if (!me || c.reason || ctx.signer?.readOnly || !relays?.length) return { machine, stop: () => machine.reset(), reason: c.reason ?? "no relays" }

  const perMinute = ctx.session.method === "nip46" ? OPEN_PER_MINUTE.nip46 : OPEN_PER_MINUTE.other
  let openedAt = []
  const tried = new Set()
  const sinceS = () => Math.floor(clock() / 1000) - settings().staleSeconds
  const sub = subscribe(ctx, uniq(relays), { kinds: [WRAP_KIND], "#p": [me], since: sinceS() }, {
    onevent: async wrap => {
      if (!wrap?.id || tried.has(wrap.id)) return
      tried.add(wrap.id)
      if (tried.size > 4000) tried.clear()
      const t = clock()
      openedAt = openedAt.filter(at => t - at < 60_000)
      if (openedAt.length >= perMinute) return
      openedAt.push(t)
      const sig = await unwrapSignal(wrap, c)
      if (sig) machine.receive(sig)
    },
  })
  return { machine, stop: () => { try { sub.close() } catch {} machine.reset() } }
}
