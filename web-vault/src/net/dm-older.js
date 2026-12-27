// Messages older than the first load, for the Messages search (search audit 2026-12-25, finding 5). The first load reads
// the newest 500 per relay (dms.js), and the search looks only at messages this page has opened, so an older one was
// never found. While someone searches, this reads on from where that load stopped, a page at a time: this browser's own
// copies first, then each inbox relay.
// What is typed never comes here: the asks are the same whatever the search is, "your messages before <date>", and
// nothing in this file takes the words.
import { AUTH_WAIT, authedSubscribe, refusedLegacy } from "./dm-read-auth.js"
import { chatStore, cryptoFor, dmFilters, dmStops, getMessages, onMessages, openLimit, openMore, openOlder, readSigning, signerStopped, waitingUntried } from "./dms.js"
import { nextUntil } from "./dm-page-end.js"
import { gapsLeft, takeGaps } from "./dm-read-back.js"
import { pool, uniq } from "./pool.js"

/** Pages read from each place before it waits for "Load older messages": 20 of 500 is 10,000 messages. */
export const AUTO_PAGES = 20
const WAIT = 8000

/** One page from one relay. -> { evs, ok }: `ok` false when it didn't answer to the end, so what it lacks isn't known. */
export function relayPage(net, url, filter, { maxWait = WAIT, ...signing } = {}) {
  return new Promise(resolve => {
    const evs = [], began = Date.now()
    let sub = null, over = false
    const end = ok => { if (over) return; over = true; clearTimeout(timer); sub?.close(); resolve({ evs, ok }) }
    // A relay that closed the ask ends it as an EOSE does, with its close right after: that is the one that counts. An
    // EOSE at the time limit is nostr-tools giving up, not the relay's answer.
    const timer = setTimeout(() => end(false), maxWait + 2 * (signing.authWait ?? AUTH_WAIT.other) + 2000)
    sub = authedSubscribe(net, [url], filter, { ...signing, maxWait, onevent: ev => evs.push(ev), onclose: ends => end(!evs.length && refusedLegacy(filter, ends[0]?.reason)),
      oneose: () => { const inTime = Date.now() - began < maxWait || evs.length > 0; queueMicrotask(() => queueMicrotask(() => end(inTime))) } })
    if (over) sub.close()
  })
}

// This account's look back: kept while the page is open, so another search goes on from here.
// places: name -> { asks: [{ filter, until, done }], failed }
let look = { pubkey: null, places: new Map(), pages: 0, busy: false, round: 0 }
const listeners = new Set()
export function onOlder(cb) { listeners.add(cb); return () => listeners.delete(cb) }
const tell = () => { for (const cb of listeners) cb() }
// A look at the relays that was cut short, or closed such a gap, changes whether everything is here.
let gapsSeen = false
onMessages(() => { const g = gapsLeft() > 0; if (g !== gapsSeen) { gapsSeen = g; tell() } })
const fresh = pubkey => { look = { pubkey, places: new Map(), pages: 0, busy: false, round: look.round + 1 } }
export const forgetOlder = () => { fresh(null); tell() }

/** Where it stands: { busy, done, failed: [relay url] }. `done`: every place has sent all it has, or failed. */
export function olderState(pubkey) {
  if (look.pubkey !== pubkey) return { busy: false, done: false, failed: [] }
  const places = [...look.places.values()]
  return { busy: look.busy, done: places.length > 0 && !gapsLeft() && places.every(p => p.failed || p.asks.every(a => a.done)), failed: [...look.places].filter(([, p]) => p.failed).map(([url]) => url) }
}

const HERE = "" // this browser's own copies
/** A page moves an ask on (dm-page-end.js): nothing older came is the end of it. */
export function movedOn(ask, evs) {
  const older = evs.some(e => ask.until === null || e.created_at < ask.until)
  if (!older && evs.length < ask.filter.limit) return { ...ask, done: true }
  return { ...ask, until: nextUntil(evs, ask.until) }
}

/**
 * Reads on while `wanted()`, a page from each place at a time, until every place is done or AUTO_PAGES went by. A
 * bunker opens each message on the person's other device, so there one call reads and opens one lot (`once`).
 * `relays`: the inbox relays, or a promise of them. `retry`: ask the places that failed again.
 * `crypto`, `chat`, `net`, `page`, `rest` are for tests.
 */
export async function loadOlder(ctx, relays, { wanted = () => true, once = ctx.session.method === "nip46", retry = false, crypto, chat, net = pool,
  page = (url, filter) => relayPage(net, url, filter, readSigning(ctx)), rest = () => new Promise(r => setTimeout(r, 0)) } = {}) {
  const me = ctx.session.pubkey
  if (cryptoFor(ctx.session, { signer: ctx.signer }).reason && !crypto) return
  if (look.pubkey !== me) fresh(me)
  if (look.busy) return
  const mine = look.round
  const same = () => look.round === mine && look.pubkey === me && getMessages().pubkey === me
  look.busy = true; tell()
  try {
    const store = chat ?? chatStore(ctx.vault)
    const add = (name, asks) => { if (!look.places.has(name)) look.places.set(name, { asks, failed: false }) }
    // Haven answers at most 1,000 at a time; the wraps kept here are all kind 1059.
    add(HERE, [{ filter: { ...dmFilters(me)[0], limit: 1000 }, until: null, done: false }])
    const online = globalThis.navigator?.onLine !== false
    const urls = online ? uniq(await Promise.resolve(relays).catch(() => [])) : []
    if (!same()) return
    for (const url of urls) { const stops = dmStops(url); add(url, dmFilters(me).map((filter, i) => ({ filter, until: stops?.[i] ?? null, done: !!stops && stops[i] === null }))) }
    if (urls.length) for (const { url, i, since, until } of takeGaps(urls)) look.places.get(url).asks.push({ filter: { ...dmFilters(me)[i], since }, until, done: false })
    if (retry) for (const p of look.places.values()) p.failed = false
    const options = { crypto, chat, rest, limit: once ? openLimit(ctx.session) : Infinity }
    for (let n = 0; n < AUTO_PAGES && same() && wanted(); n++) {
      if (!retry && signerStopped()) return // only a tap asks it again
      if (n || !retry ? waitingUntried() : getMessages().more) { // read already, not opened yet
        const r = await openMore(ctx, { crypto, auto: n > 0 || !retry })
        if (once || !r.asked || r.unreachable || r.refused === r.asked) return // a signer that doesn't answer isn't asked again on its own
        continue
      }
      const here = look.places.get(HERE), open = [...look.places].filter(([name, p]) => !p.failed && p.asks.some(a => !a.done) && (name === HERE || !here.asks.some(a => !a.done)))
      if (!open.length) return
      const found = await Promise.all(open.map(async ([name, p]) => {
        const got = await Promise.all(p.asks.map(async a => {
          if (a.done) return []
          const filter = a.until === null ? a.filter : { ...a.filter, until: a.until }
          const r = name === HERE ? await store.query(filter).then(evs => ({ evs, ok: true }), () => ({ evs: [], ok: false })) : await page(name, filter).catch(() => ({ evs: [], ok: false }))
          if (r.ok) Object.assign(a, movedOn(a, r.evs)); else p.failed = true
          return r.evs
        }))
        return { evs: got.flat(), here: name === HERE }
      }))
      if (!same()) return
      let asked = 0
      for (const f of found) {
        const r = await openOlder(ctx, f.evs, { ...options, store: !f.here })
        asked += r.asked
        if (r.unreachable || (r.asked && r.refused === r.asked)) return
      }
      look.pages++; tell()
      if (once && asked) return
    }
  } finally { if (look.round === mine) { look.busy = false; tell() } }
}
