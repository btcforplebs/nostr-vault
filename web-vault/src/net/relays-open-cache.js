// Settings › Relays re-read the account's lists (10002, and the 10050 / 10006 beside it) and re-probed every relay
// each time it opened (Relays web P4, bug+perf board 12-05). The apps keep both for a while; so does this, shared
// across opens: a list read that came back checked, and each relay's probe, are kept RELAYS_CACHE_MS. A relay not
// probed yet (one added by hand) is probed at once; Check now and Save replace what is kept.
import { latestList } from "./list-edit.js"
import { probeRelay } from "./relay-probe.js"

export const RELAYS_CACHE_MS = 5 * 60_000

const lists = new Map() // "<pubkey>:<kind>" -> { at, r }
const probes = new Map() // url -> { at, p: Promise of the probe's result }
const listKey = (ctx, kind) => `${ctx.session.pubkey}:${kind}`

/**
 * latestList, or what it last gave for this account and kind if under RELAYS_CACHE_MS old. Kept: a checked copy, and
 * "no list" when every relay asked sent its EOSE (most accounts have no 10050 or 10006, and asking for it every open is
 * what P4 is about; Tidy). Not kept: a copy that couldn't be checked, or an absent list with a relay that failed or
 * timed out, so the next open asks again. (Save checks the newest copy itself before it
 * signs, list-edit.js publishList, so a list another app changed meanwhile is still caught there.)
 */
export async function cachedList(ctx, kind, opts, { load = latestList, now = Date.now } = {}) {
  const hit = lists.get(listKey(ctx, kind))
  if (hit && now() - hit.at < RELAYS_CACHE_MS) return hit.r
  const r = await load(ctx, kind, opts)
  if (r?.checked || (r && !r.event && r.everyAnswered)) lists.set(listKey(ctx, kind), { at: now(), r })
  return r
}

/** A list this page just saved, or the newer one a refused Save found: what the next open draws. */
export function keepList(ctx, kind, event, { now = Date.now } = {}) {
  lists.set(listKey(ctx, kind), { at: now(), r: { event, checked: true } })
}

/** probeRelay(url), or its answer from under RELAYS_CACHE_MS ago (a probe still running is shared, not asked twice). */
export function cachedProbe(url, { probe = probeRelay, now = Date.now } = {}) {
  const hit = probes.get(url)
  if (hit && now() - hit.at < RELAYS_CACHE_MS) return hit.p
  const p = probe(url)
  probes.set(url, { at: now(), p })
  p.then(() => { const h = probes.get(url); if (h?.p === p) h.at = now() }, () => probes.delete(url))
  return p
}

/** Check now: the next cachedProbe(url) asks the relay again. */
export const forgetProbe = url => { probes.delete(url) }

/** Tests: start from nothing kept. */
export function clearRelaysCache() { lists.clear(); probes.clear() }
