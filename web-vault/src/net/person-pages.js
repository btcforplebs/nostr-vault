// One list of a profile (their notes, yours, or the ones that tag them) paged back per relay, always in date order.
// "Load chronological or stop" (Logen 2026-12-23): the list ends where a gap could start, and goes on once every relay
// that may hold something there has said so. The web twin of the phones' ProfilePagingCursors / ProfileRelayCursors.
//
// Each relay is asked from its own point, the oldest note it sent. Asking them all from the oldest note of the merged
// list let one sparse relay set that point, and what the others held in between was never asked for (Tom's jb55 check
// 2026-12-10). A note shows only once every relay that may hold newer ones has been read past it (`frontier`); the
// rest wait. How a page ended matters as much as what it brought:
//   answered  EOSE. Nothing older in it: that relay is at its end (`done`).
//   missed    refused, dropped, or no EOSE in time. It proves nothing, so what is below it goes on waiting. Two pages
//             in a row while others answered: the relay is set `aside`, so one dead relay can't hold the list for good.
//   unsent    the page never went out (offline, the minute's budget or Brave's sockets used up): not a miss.
//   barred    this browser won't ask it at all (Never Connect, a dead host, plain ws, the day's budget): set aside.
import { normalizeURL } from "nostr-tools/utils"
import { blockedPlain, isDead, pool } from "./pool.js"

/** How many extra rounds one page spends reading relays down to notes held already. */
export const GAP_ROUNDS = 3
/** Pages in a row a relay may miss, while others answer, before it is set aside. */
export const MISSES = 2
/** The longest pause between two notes the list goes over while a relay hasn't answered yet. */
export const RUN_GAP_S = 2 * 86_400
/** A list opened again asks from a little before it was last read: a relay may have got a note late. */
const LATE_S = 60
export const PAGE_WAIT_MS = 8000

const key = u => { try { return normalizeURL(u) } catch { return u } }
const nowS = () => Math.floor(Date.now() / 1000)

/** Where each relay is in one list: relay -> { state: "new" | "open" | "done" | "aside", until, at, below, misses, quiet,
 *  ended, heard }. `until`: the oldest note it sent. `at`: when it was read from the top. `below`: on a list opened again,
 *  the part read last time, which it joins once the new notes above are read. `ended`: how its last ask of
 *  this page went, `heard`: whether any was answered, until settle(). */
export class RelayBook extends Map {
  turn = 0 // moves when the list is opened again: a page still out from before leaves it alone
  waiting = false // more relays are still being looked up
  silent = false // no relay answered the last page
  more = true
  shown = 0; last = null // what the screen has: how many, and the last of them
  trusted = new Set() // ids on the list when it had no gap
  kept = null // how far down that was in an earlier page load (wholePart), until this one knows for itself
  keep = null // (list) => void: gets the list each time it has no gap, to keep for the next page load
  recall = null // () => the part kept from a visit with their own relay list, or null
  old = new Map() // the relays as they were before it was opened again
  forget() { this.clear(); this.old.clear(); this.trusted.clear(); this.kept = null; this.shown = 0; this.last = null; this.silent = false; this.more = true; this.turn++ }
}
export const relayCursors = () => new RelayBook()

/** Puts `relays` in the book: nothing below the newest notes is complete until each has said something. */
function plan(book, relays) {
  for (const url of relays) {
    const k = key(url)
    if (book.has(k)) continue
    const c = { url, state: "new", until: undefined, misses: 0 }, was = book.old?.get(k)
    if (was?.state === "aside") c.misses = MISSES - 1 // another chance, once
    const read = was?.below ?? (was?.state === "new" ? null : was)
    if (read?.at != null) c.below = { at: read.at, until: read.until, state: read.state === "done" ? "done" : "open" }
    if (c.below?.state === "open" && c.below.until == null) delete c.below
    book.set(k, c)
  }
}

/** Opened again with a relay it didn't have: what had no gap without that relay says nothing now. What an earlier visit
 *  read from the right relays still does. */
function widened(book, relays) {
  if (!book.old.size || relays.every(u => book.old.has(key(u)))) return
  book.trusted.clear()
  book.kept = book.recall?.() ?? null
}

/** One relay's page into its point. `until` / `since`: what it was asked for. */
function put(c, evs, { until, since, ended = "answered" }) {
  const at = evs.filter(e => until == null || e.created_at <= until)
  const oldest = at.length ? Math.min(...at.map(e => e.created_at)) : undefined
  c.ended = ended
  if (oldest != null && (until == null || oldest < until)) {
    // Cut short, it still goes on from what came.
    c.until = oldest; c.state = "open"
    if (ended === "missed") c.ended = "answered"
  } else if (ended === "answered") {
    if (evs.length && !at.length) c.ended = "missed" // only newer ones: it doesn't heed `until`, so there is no way down
    else if (at.length > 1) { c.until = until - 1; c.state = "open" } // all in the second it was asked from: step past it, or it loops
    else if (since != null) { c.until = since; c.state = "open" } // read down to `since`, no further
    else c.state = "done"
  }
  if (c.ended === "answered") c.heard = true
  if (c.below && c.state !== "new" && (c.state === "done" || c.until <= c.below.at - LATE_S)) {
    c.state = c.below.state; c.until = c.below.until
    delete c.below
  }
}

/** Puts one relay's answer to an ask made at or before `until` (undefined: the newest page), and from `since` on, in the book. */
export function noteAnswer(book, relay, evs, asked = {}) {
  plan(book, [relay])
  put(book.get(key(relay)), evs, asked)
}

const entries = (book, f = () => true) => [...book.values()].filter(f)
const live = book => entries(book, c => c.state === "new" || c.state === "open")
/** A relay hasn't been heard at all yet, so where the list is complete to isn't known. */
const unsettled = book => book.waiting || entries(book).some(c => c.state === "new")

/** The shallowest point of the relays that have answered and still have more. */
function floorOf(book) {
  let f
  for (const c of book.values()) if (c.state !== "aside") for (const p of [c, c.below]) if (p?.state === "open" && (f == null || p.until > f)) f = p.until
  return f
}
/** The oldest time the list is complete down to: undefined when no relay has more (nothing is held back then),
 *  Infinity while one hasn't been heard. */
export const frontier = book => (unsettled(book) ? Infinity : floorOf(book))

/** `list` without the notes below the frontier (a gap may sit above them). */
export function clip(list, book) {
  const f = frontier(book)
  return f == null ? list : list.filter(e => e.created_at >= f)
}

/** The unbroken run at the top of `list` (newest first): it stops at a pause longer than RUN_GAP_S, unless both notes
 *  were on the list when it had no gap. */
export function run(list, trusted = new Set(), now = nowS()) {
  let last = null
  const end = list.findIndex(e => {
    const at = Math.min(e.created_at, now) // a note dated ahead is no pause
    const stop = last && last.at - at > RUN_GAP_S && !(trusted.has(last.id) && trusted.has(e.id))
    last = { id: e.id, at }
    return stop
  })
  return end < 0 ? list : list.slice(0, end)
}

/** Notes of a list without a gap named for the next page load: as many as the people store keeps. */
export const WHOLE_IDS = 50
const short = id => id.slice(0, 12)
/** A list that has no gap, as kept for the next page load: from when to when. `ids`: also which notes, for a store that
 *  may not have them all by then. `ahead`: the ones dated after `now`, by id: the time up to there says nothing about a
 *  note that comes later. */
export function wholeMark(list, { ids = false, now = nowS() } = {}) {
  const top = ids ? list.slice(0, WHOLE_IDS) : list, ahead = top.filter(e => e.created_at > now).map(e => short(e.id))
  return top.length ? { to: Math.min(top[0].created_at, now), from: top.at(-1).created_at, ...(ids ? { ids: top.map(e => short(e.id)) } : {}), ...(ahead.length ? { ahead } : {}) } : null
}
/** The notes of `held` in the part `mark` stands for; with `ids`, down to the first of them that isn't held. -> Set(id) */
export function wholePart(held, mark) {
  let { to, from, ids, ahead = [] } = mark
  if (ids) {
    const has = new Map(held.map(e => [short(e.id), e])), top = ids.findIndex(i => has.has(i))
    if (top < 0) return new Set()
    let i = top
    while (i + 1 < ids.length && has.has(ids[i + 1])) i++
    to = Math.min(to, has.get(ids[top]).created_at); from = has.get(ids[i]).created_at
    ahead = ahead.filter(a => { const at = ids.indexOf(a); return at >= top && at <= i })
  }
  return new Set(held.filter(e => (e.created_at <= to && e.created_at >= from) || ahead.includes(short(e.id))).map(e => e.id))
}

/** What may show of the notes held: down to the frontier, or, while a relay hasn't been heard, the unbroken run at the
 *  top. `read(n)` -> the newest n held, newest first; at least `want`, and always past `past`. */
async function look(book, read, want, past) {
  let all = await read(want)
  while (past != null && all.length >= want && all.at(-1).created_at > past) all = await read(want *= 2)
  const f = floorOf(book)
  const list = f == null ? all : all.filter(e => e.created_at >= f)
  book.more = all.length >= want || book.waiting || live(book).length > 0
  if (!unsettled(book)) return list
  if (book.kept) book.trusted = wholePart(all, book.kept)
  return run(list, book.trusted)
}

/** `list` is what the screen shows now. */
function shows(book, list) {
  book.shown = list.length
  book.last = list.at(-1) ?? null
  if (!unsettled(book)) {
    book.trusted = new Set(list.map(e => e.id)); book.kept = null
    if (list.length) book.keep?.(list)
  }
  return list
}

/** What useNoteStream needs to know with a list: `wait`: a relay was quiet on the last page, so the next automatic one waits. */
export const pageState = (book, list) => ({ list, more: book.more, silent: book.silent, wait: live(book).some(c => c.quiet) })

/** One page from each of `relays`, each at or before its own point (`since`: no further back than that), the points
 *  moved on. A relay that has already missed this page isn't asked again in it. `ask([relay], filter)` -> { events, ended },
 *  or a plain list for a whole answer. `witness`: a finished relay asked only whether anyone answers. -> every event heard */
export async function pageRelays(book, relays, filter, ask, { since, witness } = {}) {
  plan(book, relays)
  const one = async (url, f) => {
    try { const r = await ask([url], f); return Array.isArray(r) ? { events: r, ended: "answered" } : r } catch { return { events: [], ended: "missed" } }
  }
  const pages = await Promise.all([...new Set([...relays, ...(witness ? [witness] : [])].map(key))].map(async k => {
    const c = book.get(k) // held on to: the list may be opened again meanwhile, with entries of its own
    if (c.state === "done" && witness && k === key(witness)) { c.ended = (await one(c.url, { ...filter, limit: 1 })).ended; c.heard = c.ended === "answered"; return [] }
    if (c.state === "done" || c.state === "aside" || (c.ended && c.ended !== "answered")) return []
    const until = c.until, from = c.below ? c.below.at - LATE_S : since
    if (from != null && until != null && until <= from) return []
    if (until == null) c.at = nowS()
    const { events, ended } = await one(c.url, { ...filter, ...(until != null ? { until } : {}), ...(from != null ? { since: from } : {}) })
    put(c, events, { until, since: from, ended })
    return events
  }))
  return pages.flat()
}

/** The page is over: who missed it, who is set aside, and whether anyone answered. */
export function settle(book) {
  const told = entries(book, c => c.ended), heard = told.some(c => c.heard)
  for (const c of told) {
    const { ended, heard: spoke } = c
    c.ended = null; c.heard = false
    c.quiet = ended !== "answered"
    if (ended === "barred") c.state = "aside"
    else if (spoke) c.misses = 0
    else if (ended === "missed" && heard && ++c.misses >= MISSES && c.state !== "done") c.state = "aside"
  }
  book.silent = !heard && live(book).length > 0
}

/** Calls `fn` at most once every `ms`, the first at once and the last never dropped. -> the throttled function */
export function throttled(fn, ms) {
  let at = 0, timer = null
  return () => {
    if (timer) return
    const wait = Math.max(0, at + ms - Date.now())
    timer = setTimeout(() => { timer = null; at = Date.now(); fn() }, wait)
  }
}

/**
 * The opening list, also when it is opened again (then each relay is asked only for what is newer than its last read,
 * and joins what it had). `first`: the relays known now; `rest`: a promise of more. `page(relays, { since, onNotes })`
 * asks one round (pageRelays) and keeps what comes; `read(n, until)` -> the newest n held, newest first. `show(list)`
 * gets what may show meanwhile. `retry()`: one more round when they answered with nothing at all. -> the list
 */
export async function openPages(book, { first, rest, page, read, limit, show = () => {}, drawMs = 150, retry }) {
  const turn = ++book.turn, again = book.shown, ours = () => turn === book.turn
  book.old = new Map(book)
  book.clear()
  book.silent = false; book.waiting = !!rest
  widened(book, first)
  plan(book, first)
  const want = Math.max(limit, again)
  const draw = async () => {
    const list = await look(book, read, want)
    // Opened again: the list stays as it is until there is more to show, not less.
    if (ours() && list.length && list.length >= again) show(list)
  }
  await draw()
  const onNotes = throttled(draw, drawMs)
  const early = page(first, { onNotes }).then(draw)
  let late = null
  if (rest) {
    const urls = (await rest).filter(u => ours() && !book.has(key(u)))
    if (ours()) { widened(book, urls); plan(book, urls); book.waiting = false }
    late = urls.length ? page(urls, { onNotes }) : null
  }
  await Promise.all([early, late])
  // Down to what was read last time, then to the newest note held from before: else the list would stop above it.
  for (let i = 0; i < GAP_ROUNDS && ours(); i++) {
    const on = entries(book, c => c.state === "open" && c.ended === "answered"), above = on.filter(c => c.below), f = frontier(book)
    if (above.length) { await page(above.map(c => c.url), {}); continue }
    if (f == null || f === Infinity) break
    const under = (await read(1, f - 1))[0]
    if (!under) break
    await page(on.filter(c => c.until > under.created_at).map(c => c.url), {})
    if (frontier(book) === f) break
  }
  if (retry && ours() && entries(book).some(c => c.ended === "answered") && !(await read(1)).length) {
    for (const c of entries(book, c => c.ended === "answered")) Object.assign(c, { state: "new", until: undefined, ended: null })
    await retry()
  }
  if (!ours()) return look(book, read, want)
  settle(book)
  return shows(book, await look(book, read, want))
}

/** One page further back: what is held already if it may show, else every relay that still has more is asked from its
 *  own point. -> the whole list, newest first */
export async function olderPages(book, { page, read, limit }) {
  const turn = book.turn, last = book.last, want = book.shown + limit, past = last?.created_at
  const longer = l => l.length > 0 && (!last || (l.at(-1).id !== last.id && l.at(-1).created_at <= past))
  const list = await look(book, read, want, past)
  if (longer(list)) {
    if (turn !== book.turn) return list
    book.silent = false // what is held goes on by itself; the relays are asked at its end
    return shows(book, list)
  }
  const due = live(book)
  // Only quiet relays are left: is it them, or us? A finished one tells.
  const witness = due.every(c => c.quiet) ? entries(book, c => c.state === "done")[0]?.url : undefined
  await page(due.map(c => c.url), { witness })
  // A relay heard late starts at the top: read it down to the list's end, so notes on the screen don't have to wait for it.
  for (let i = 0; i < GAP_ROUNDS && turn === book.turn; i++) {
    const behind = entries(book, c => c.state === "open" && c.ended === "answered" && (c.below || (past != null && c.until > past)))
    if (!behind.length) break
    await page(behind.map(c => c.url), { since: past })
  }
  if (turn !== book.turn) return look(book, read, want, past)
  settle(book)
  return shows(book, await look(book, read, want, past))
}

/** This browser will not ask `url` at all, today at least. */
function barred(url) {
  try {
    if (pool.signerRelays.has(normalizeURL(url))) return false
    return isDead(url) || !!pool.neverConnect(url) || blockedPlain(url, pool.pageProtocol()) || pool.budget.left(url)?.day <= 0
  } catch { return true }
}
const UNSENT = /^relay skipped/ // pool.js: the budget or Brave's sockets are used up

/**
 * One page from one relay, and how it ended. pool.querySync can't say: an EOSE, a refusal, a dropped socket and a
 * timeout all come back as a list. A relay cooling down after a failed connect is dialled once anyway (a page is what
 * the user is waiting for); if that fails too, its cool-down stays as it was for everyone else.
 * -> { events, ended: "answered" | "missed" | "unsent" | "barred" }
 */
export async function askPage(url, filter, { maxWait = PAGE_WAIT_MS, onevent } = {}) {
  const events = []
  if (barred(url)) return { events, ended: "barred" }
  if (pool.isOffline()) return { events, ended: "unsent" }
  let sub = null, over = false, invalid = false, watch, stop
  const end = new Promise(r => { stop = r })
  const timer = setTimeout(() => stop("missed"), maxWait)
  const k = normalizeURL(url), cool = pool.coolDowns.get(k)
  if (cool) pool.coolDowns.set(k, { ...cool, until: 0 })
  pool.ensureRelay(url, { connectionTimeout: maxWait }).then(relay => {
    if (over) return
    // A dropped socket comes back by itself and asks again with a `since` (nostr-tools): its EOSE then is no end.
    const ws = relay.ws, up = () => relay.connected && relay.ws === ws
    watch = setInterval(() => { if (!up()) stop("missed") }, 250)
    sub = relay.subscribe([{ ...filter }], {
      eoseTimeout: maxWait * 2, // ours ends the page first, so an EOSE here is the relay's own
      onevent(ev) { if (!over) { events.push(ev); onevent?.(ev) } },
      oninvalidevent() { invalid = true },
      oneose() { stop(up() && (events.length || !invalid) ? "answered" : "missed") },
      onclose() { stop("missed") },
    })
  }).catch(err => {
    if (cool) pool.coolDowns.set(k, cool)
    stop(err?.refused || UNSENT.test(String(err?.message ?? err)) ? "unsent" : "missed")
  })
  const ended = await end
  over = true
  clearTimeout(timer); clearInterval(watch)
  if (sub) { clearTimeout(sub.eoseTimeoutHandle); sub.close("page over") }
  return { events, ended }
}
