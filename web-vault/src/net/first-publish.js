// A new account's first events (relay list, inbox list, profile, follow list) must reach a relay. They used to be sent
// once with nostr-tools' 3 s connect: if both starter relays missed it the follow list was never sent anywhere, and the
// new user landed on an empty feed (RESEARCH/NV_FIRST_RUN_WEB_2026_12_03.md, Break A; Logen go ee12548d). Now:
// - each send gives a relay FIRST_CONNECT_MS to open, not 3 s;
// - one backup relay (BACKUP_RELAY, never nos.lol or damus) gets a copy too, so another device that looks on the
//   default relays finds the list even if the account's own relays never answered;
// - the signed events are kept in this browser ("nv-first-publish:<pubkey>") before the first send, and sent again on
//   a backoff and when the browser comes back online, until a relay has taken each one. A reload resumes the queue
//   (main.jsx resumeFirstPublish). Nothing is ever dropped except by a relay's OK (or sign-out, which forgets the
//   account's keys in this browser: haven/vault.js accountKeys).
import { pool, isDead, uniq } from "./pool.js"
import { firstTaken } from "./actions.js"
import { starterList } from "./new-account.js"

/** The backup relay: in DEFAULT_RELAYS (so lookups that fall back to the defaults read it), takes posts from anyone. */
export const BACKUP_RELAY = "wss://relay.snort.social"
/** How long one relay gets to open for these sends (nostr-tools' pool default is 3 s). */
export const FIRST_CONNECT_MS = 10000
/** Waits between rounds, in ms; the last one repeats. The browser coming back online cuts a wait short. */
export const RETRY_MS = [2000, 5000, 10000, 20000, 30000, 60000]

const KEY = "nv-first-publish"
const storeKey = pk => `${KEY}:${pk}`

/** Where the first events go: the relay step's list, then the backup relay; dead hosts left out, each once. */
export const publishTargets = relays => uniq([...starterList(relays), BACKUP_RELAY]).filter(u => !isDead(u))

export const loadPending = (pk, storage = globalThis.localStorage) => {
  try { const v = JSON.parse(storage?.getItem(storeKey(pk)) ?? "null"); return v && Array.isArray(v.events) ? v : null } catch { return null }
}
export const savePending = (pk, value, storage = globalThis.localStorage) => {
  try { value?.events?.length ? storage?.setItem(storeKey(pk), JSON.stringify(value)) : storage?.removeItem(storeKey(pk)) } catch {}
}

const listeners = new Set()
const running = new Map() // pubkey -> { pending, round }
/** Pubkeys whose first events no relay has taken yet (this tab's runs). `fn(pubkeys)` on every change. */
export const onFirstPublishChange = fn => { listeners.add(fn); fn(stillPending()); return () => listeners.delete(fn) }
export const stillPending = () => [...running].filter(([, r]) => r.pending.length).map(([pk]) => pk)
const changed = () => { const now = stillPending(); listeners.forEach(fn => { try { fn(now) } catch {} }) }

const defaultPublish = (urls, ev) => pool.publish(urls, ev, { maxWait: FIRST_CONNECT_MS })
const defaultSleep = ms => new Promise(done => {
  const w = globalThis.window
  const finish = () => { clearTimeout(t); w?.removeEventListener?.("online", finish); done() }
  const t = setTimeout(finish, ms)
  w?.addEventListener?.("online", finish)
})

/** One round: send each event to every target, wait for the first OK (or every relay failing). -> the events no relay took. */
export async function sendRound(events, { relays, publish = defaultPublish } = {}) {
  const targets = publishTargets(relays)
  const taken = await Promise.all(events.map(ev => firstTaken(publish(targets, ev)).then(i => i >= 0, () => false)))
  return events.filter((_, i) => !taken[i])
}

/**
 * Keep sending `events` until a relay has taken each one. Saved first, so a closed tab resumes on the next load.
 * -> { first: Promise<events left after the first round>, done: Promise<void> (when nothing is left) }.
 * A second call for the same account while one runs joins it (its events are added to what is left).
 */
export function keepSending(pubkey, events, { relays, publish = defaultPublish, sleep = defaultSleep, storage = globalThis.localStorage, retryMs = RETRY_MS } = {}) {
  const have = running.get(pubkey)
  if (have) {
    const ids = new Set(have.pending.map(e => e.id))
    have.pending.push(...events.filter(e => !ids.has(e.id)))
    savePending(pubkey, { relays: have.relays, events: have.pending }, storage)
    changed()
    return { first: have.first, done: have.done }
  }
  const run = { pending: [...events], relays }
  running.set(pubkey, run)
  savePending(pubkey, { relays, events: run.pending }, storage)
  changed()
  let firstDone
  run.first = new Promise(r => { firstDone = r })
  run.done = (async () => {
    for (let round = 0; run.pending.length; round++) {
      const batch = [...run.pending]
      const left = await sendRound(batch, { relays, publish }).catch(() => batch)
      const sent = new Set(batch.filter(e => !left.includes(e)).map(e => e.id))
      run.pending = run.pending.filter(e => !sent.has(e.id))
      savePending(pubkey, { relays, events: run.pending }, storage)
      changed()
      if (round === 0) firstDone([...run.pending])
      if (!run.pending.length) break
      await sleep(retryMs[Math.min(round, retryMs.length - 1)])
    }
    firstDone([])
    running.delete(pubkey)
    changed()
  })()
  return { first: run.first, done: run.done }
}

/** On sign-in: anything a closed tab left unsent goes out again. -> the run, or null when nothing was left. */
export function resumeFirstPublish(pubkey, opts = {}) {
  const left = loadPending(pubkey, opts.storage ?? globalThis.localStorage)
  if (!left?.events?.length) return null
  return keepSending(pubkey, left.events, { ...opts, relays: left.relays })
}

/** Tests only. */
export const _reset = () => { running.clear(); changed() }
