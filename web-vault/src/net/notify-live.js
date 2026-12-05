// New Vault activity as it is published, not a minute later (RT-1, bug+perf board 12-05): one live REQ for what tags
// the user, kept open on the notify watch's relays (feed-live.js watchLive), each arrival stored in Haven's inbox and
// handed on at once. The watch's poll stays as the fallback, slower while this is up (notify-watch.js pollDelay).
//
// The poll is also the Vault's only one (V-W3): a screen that wants more asked each round (the Vault list: own likes,
// zaps given) adds it here, and hears when a round, or a live arrival, has been filed.
import { pool } from "./pool.js"
import { watchLive } from "./feed-live.js"
import { INBOUND_KINDS, isFuture } from "./vault-lists.js"

/** A live arrival is handed on this soon: a burst of likes draws once, a reply shows within a second. */
export const MENTION_BATCH_MS = 300

/**
 * Keeps `{ kinds: INBOUND_KINDS, "#p": [me] }` open on `relays` from now. Each new event is kept in Haven's inbox; zap
 * receipts only once `trust` has checked them (the poll asks for one that can't be checked yet). `onArrive(evs)` gets
 * each batch kept; `onReopen()` when every relay dropped it and it opened again (the caller polls what was missed).
 * -> { close(), up(): whether a relay holds it now (it answered EOSE and hasn't closed it since) }
 */
export function watchMentions({ vault, me, relays, trust = async evs => evs, onArrive, onReopen = () => {},
  subscribe = (urls, filter, params) => pool.subscribeMany(urls, filter, params), batchMs = MENTION_BATCH_MS, ...rest }) {
  let open = 0
  const sub = (urls, filter, params) => {
    let eosed = false
    const s = subscribe(urls, filter, {
      ...params,
      oneose: () => { if (!eosed) { eosed = true; open++ } params.oneose?.() },
      onclose: reasons => { if (eosed) { eosed = false; open-- } params.onclose?.(reasons) },
    })
    return { close: () => { if (eosed) { eosed = false; open-- } s.close() } }
  }
  const keep = ev => INBOUND_KINDS.includes(ev.kind) && ev.tags?.some(t => t[0] === "p" && t[1] === me) && !isFuture(ev)
  const save = async evs => {
    const rest = evs.filter(e => e.kind !== 9735), zaps = evs.filter(e => e.kind === 9735)
    const ok = [...rest, ...(zaps.length ? await trust(zaps).catch(() => []) : [])]
    if (vault?.inbox) await Promise.all(ok.map(e => vault.inbox.event(e)))
    kept = ok
    return ok.length
  }
  let kept = []
  const close = watchLive({ ...rest, filters: [{ kinds: INBOUND_KINDS, "#p": [me] }], relays, keep, save, batchMs, subscribe: sub,
    onNotes: (evs, o) => onArrive?.(o?.unsaved ? evs.filter(e => e.kind !== 9735) : kept), onReopen })
  return { close, up: () => open > 0 }
}

// ---- One poll for the Vault ----

const work = new Set(), rounds = new Set()
/** `fn()` runs with every notify round (a promise; its failure is its own). -> remove */
export const addRoundWork = fn => { work.add(fn); return () => work.delete(fn) }
/** `cb({ live })` is called once a round's answers, or a live arrival (`live` true), are filed in Haven. -> remove */
export const onRound = cb => { rounds.add(cb); return () => rounds.delete(cb) }
/** The round work registered now, started. -> its promises */
export const roundWork = () => [...work].map(fn => Promise.resolve().then(fn).catch(() => {}))
export const roundDone = info => { for (const cb of [...rounds]) try { cb(info) } catch {} }
