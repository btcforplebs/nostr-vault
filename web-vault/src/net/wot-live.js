// Who on your web is live right now, for the Web of Trust tab's rings and Live button: streams (kind 30311) from your
// read relays, and HiveTalk rooms (who's in them from its API, their pages from kind 30312). Read-only: nothing is
// signed or posted. It asks while the globe is on screen (`start`), then every REFRESH_MS. Who was live shows at once
// (wot-live-book.js), and each answer as it comes in: nothing waits for the slowest relay or room, and HiveTalk not
// answering never holds back the streams. The web twin of Apple Services/WotLiveLensService.swift and Android
// WotLiveLensService.kt.
import { LIVE_KIND, liveRelays } from "../readers/live.js"
import { liveHost } from "../readers/live-host.js"
import { ownPubkeys } from "../session.js"
import { pool } from "./pool.js"
import { WotLiveBook, since, tagValue } from "./wot-live-book.js"
import { HIVE_API, HIVE_RELAYS, ROOM_KIND, announcesOf, prefixIndex, roomNames, roomPeople, roomSession, roomsToAsk, streamSessions } from "./wot-live-sessions.js"

export const REFRESH_MS = 90_000
const ASK_MS = 10_000
/** Rooms asked about in a round, and how many of them at once. */
const MAX_ROOMS = 40, ROOMS_AT_ONCE = 6
/** Streams asked for by name in a round (WotLiveBook.onAir). */
const MAX_NAMED = 50
/** Answers come in bursts: one update for each. */
const BURST_MS = 250
/** Named so sign-out's wipe takes it (haven/vault.js accountKeys). */
export const liveKey = account => `nv-wot-live:${account}`

/** Asks one relay. -> true when it sent all it has */
async function askRelay(url, filters, onEvent) {
  let relay
  try { relay = await pool.ensureRelay(url, { connectionTimeout: ASK_MS }) } catch { return false }
  return new Promise(resolve => {
    let sub = null, finished = false
    const done = all => { if (finished) return; finished = true; clearTimeout(timer); try { sub?.close() } catch {} resolve(all) }
    const timer = setTimeout(() => done(false), ASK_MS)
    // Its own timeout far past ours, so only a real EOSE ends it as answered.
    try { sub = relay.subscribe(filters, { eoseTimeout: ASK_MS * 10, onevent: onEvent, oneose: () => done(true), onclose: () => done(false) }) } catch { done(false) }
  })
}

/** HiveTalk's answer as JSON, or null when it gave none (or the browser may not read it). */
async function getJson(url) {
  try {
    const r = await fetch(url, { headers: { Accept: "application/json" }, credentials: "omit", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(ASK_MS) })
    return r.ok ? await r.json() : null
  } catch { return null }
}

const sameSet = (a, b) => a === b || (a.size === b.size && [...a].every(x => b.has(x)))
const same = (a, b) => JSON.stringify(a, plain) === JSON.stringify(b, plain)
const plain = (_, v) => (v instanceof Set ? [...v] : v)

/** One lens. The arguments are for tests; the page uses `wotLive` below. */
export function createWotLive({ ask = askRelay, json = getJson, storage = globalThis.localStorage, clock = () => Math.floor(Date.now() / 1000), doc = globalThis.document,
  signedIn = account => ownPubkeys(storage).has(account), burstMs = BURST_MS, refreshMs = REFRESH_MS } = {}) {
  let account = null, relays = [], web = new Set(), blocked = new Set(), resolve = null
  let book = new WotLiveBook(), announces = new Map()
  let state = { sessions: [], looked: false }
  let run = 0, running = false, again = null, burst = null // `run`: a stopped round's late answers are dropped
  const listeners = new Set()
  const show = next => { state = next; for (const cb of listeners) cb() }

  const publish = () => {
    const now = clock(), rooms = book.freshRooms(now)
    const sessions = streamSessions(book.streams.values(), { web, blocked, now })
    if (rooms.length) {
      resolve ??= prefixIndex(web)
      for (const r of rooms) { const s = roomSession(r, { resolve, blocked, announce: announces.get(r.name) }); if (s) sessions.push(s) }
    }
    if (!same(sessions, state.sessions)) show({ ...state, sessions })
  }
  const publishSoon = () => { burst ??= setTimeout(() => { burst = null; publish() }, burstMs) }

  /** Who is in each room, a few at a time; each shows as it answers. No answer keeps who was there, until ROOM_FRESH. */
  const askRooms = async (names, on) => {
    const waiting = [...names]
    const worker = async () => {
      for (let name; on() && (name = waiting.shift()) !== undefined;) {
        const got = await json(`${HIVE_API}list-users?roomName=${encodeURIComponent(name)}`)
        if (got !== null && on()) { book.setRoom(name, roomPeople(got), clock()); publishSoon() }
      }
    }
    await Promise.all(Array.from({ length: ROOMS_AT_ONCE }, worker))
  }

  const askStreams = async on => {
    const now = clock(), filters = [{ kinds: [LIVE_KIND], since: since(now), limit: 300 }]
    const known = book.onAir(web, now).slice(0, MAX_NAMED)
    if (known.length) filters.push({ kinds: [LIVE_KIND], authors: [...new Set(known.map(e => e.pubkey))], "#d": [...new Set(known.map(e => tagValue("d", e.tags)))] })
    const take = ev => { if (on() && ev?.kind === LIVE_KIND && book.take(ev, clock()) && web.has(liveHost(ev))) publishSoon() }
    const urls = liveRelays(relays)
    return (await Promise.all(urls.map(u => ask(u, filters, take)))).every(Boolean)
  }

  const askHive = async on => {
    const newest = new Map() // the newest 30312 per room this round: a spammer's names never pile up past it
    const take = ev => { const room = ev?.kind === ROOM_KIND && tagValue("room", ev.tags); if (room && !(newest.get(room)?.created_at >= ev.created_at)) newest.set(room, ev) }
    const announced = Promise.all(HIVE_RELAYS.map(u => ask(u, [{ kinds: [ROOM_KIND], limit: 300 }], take)))
    // The rooms HiveTalk says are running, without waiting for the relays.
    const listed = await json(`${HIVE_API}list-rooms`)
    const names = [...new Set(listed === null ? [] : roomNames(listed))].slice(0, MAX_ROOMS)
    await askRooms(names, on)
    await announced
    if (!on()) return
    announces = announcesOf(newest.values())
    const all = roomsToAsk(names, announces, clock(), MAX_ROOMS)
    await askRooms(all.filter(n => !names.includes(n)), on)
    if (on() && listed !== null) book.keepRooms(new Set(all))
  }

  const round = async mine => {
    const on = () => running && mine === run
    book.beginRound(clock())
    const [everyRelayAnswered] = await Promise.all([askStreams(on), askHive(on)])
    if (!on()) return // cut short: no answer isn't "not live"
    book.endRound(everyRelayAnswered)
    publish()
    if (!state.looked) show({ ...state, looked: true })
    try { if (signedIn(account)) storage?.setItem(liveKey(account), book.save(web, clock())) } catch {}
    again = setTimeout(() => { again = null; if (doc?.visibilityState === "hidden") waiting = true; else round(mine) }, refreshMs)
  }
  let waiting = false // a round came due with the page hidden: it runs when the page is back
  const back = () => { if (waiting && running && doc.visibilityState !== "hidden") { waiting = false; round(run) } }

  const begin = () => { clearTimeout(again); again = null; waiting = false; run++; publish(); round(run) }
  return {
    get: () => state,
    on(cb) { listeners.add(cb); return () => listeners.delete(cb) },
    /** Whose web, its relays and blocks. `web`: a Set of everyone on it, at every hop; it grows as your follows and your
     *  ranking load, and whoever is live in it shows right then. */
    set(next) {
      const other = next.account !== account, asks = other || liveRelays(next.relays).join() !== liveRelays(relays).join()
      if (other) {
        let kept = null
        try { kept = storage?.getItem(liveKey(next.account)) ?? null } catch {}
        book = kept ? WotLiveBook.load(kept, clock()) : new WotLiveBook()
        announces = new Map()
        state = { sessions: [], looked: false }
      }
      if (!sameSet(next.web, web)) resolve = null
      ;({ account, relays, web, blocked } = next)
      if (running && asks) begin(); else publish()
    },
    /** The globe is on screen: shows who was live, asks now, and then every REFRESH_MS. -> stop */
    start() {
      running = true
      doc?.addEventListener?.("visibilitychange", back)
      begin()
      return () => { running = false; run++; clearTimeout(again); clearTimeout(burst); again = burst = null; doc?.removeEventListener?.("visibilitychange", back) }
    },
  }
}

export const wotLive = createWotLive()
