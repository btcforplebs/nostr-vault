// Reading one account's messages from one extra relay (dm-extra-relays.js): a connection of its own, outside the pool,
// which signs in to the account's relays and shares its sockets. Here nothing but REQ and CLOSE is ever sent: no
// sign-in, no event, and no message asked for by its id. The JS twin of haven-go/extra_relays.go extraRead.
import { asksSignIn } from "./auth-wording.js"
import { nextUntil, OVERLAP } from "./dm-page-end.js"
import { verifyRelayEvent } from "./pool.js"

export const PAGE = 500
/** A wrap's backdate (2 days) and a late delivery (6 h), in seconds. */
export const RECENT = 54 * 3600
const DIAL_MS = 10_000, QUIET_MS = 10_000, BUDGET_MS = 5 * 60_000
// A relay that ignores the page size is read on to the end of its answer, to these limits.
const ANSWER_MAX = 5000, ANSWER_MAX_BYTES = 16 << 20
const ORDER_MIN = 10 // too few of a kind say nothing about the order
const JUNK_MAX = 100 // this many things we didn't ask for, and nothing we did: not an answer
const KINDS = [4, 1059], HEX64 = /^[0-9a-f]{64}$/

/** Why a read stopped. `why`: "sign-in", "store", "stopped" (we left), or "relay" (dead, silent, cut off, no use). */
const stop = (why, text, events = []) => Object.assign(new Error(text), { why, events })

/** `ev` is a message for `me` as far as its shape goes; its signature is checked later. */
const shaped = (ev, me) => !!ev && typeof ev === "object" && HEX64.test(ev.id) && KINDS.includes(ev.kind) && Number.isSafeInteger(ev.created_at) && ev.created_at >= 0 &&
  Array.isArray(ev.tags) && ev.tags.some(t => Array.isArray(t) && t[0] === "p" && t[1] === me)

/** Oldest first, a cut answer leaves out the newest, and the paging goes the other way. Within a kind, as a relay may
 *  answer from one store after the other. */
export const oldestFirst = events => KINDS.some(kind => {
  const of = events.filter(ev => ev.kind === kind)
  return of.length >= ORDER_MIN && of[0].created_at < of.at(-1).created_at
})

/** How many of a page are of each kind, the most of any one: some relays limit each kind on its own. */
const mostOfAKind = page => Math.max(0, ...KINDS.map(kind => page.filter(ev => ev.kind === kind).length))
/** Where the next page starts (dm-page-end.js): one message with an old date, live or forged, doesn't move it. With a
 *  limit per kind, the kind that got least far back decides; a kind with few messages here wasn't cut. */
function endOf(page, until) {
  const most = mostOfAKind(page)
  return Math.max(...KINDS.map(kind => page.filter(ev => ev.kind === kind)).filter(of => of.length && of.length * 2 >= most).map(of => nextUntil(of, until || null)))
}

function connect(url, { WS, signal, dialMs, quietMs }) {
  let ws, ask = null, n = 0, over = null // over: why the connection is no use any more
  const finish = err => { const a = ask; if (!a) return; ask = null; clearTimeout(a.quiet); if (err) { err.events = a.events; a.no(err) } else a.ok(a.events) }
  const end = err => { over ??= err; finish(over); try { ws?.close() } catch {} }
  const left = () => end(stop("stopped", "left"))
  const listen = data => {
    const a = ask
    if (!a || typeof data !== "string") return
    a.size += data.length
    if (a.size > ANSWER_MAX_BYTES) return end(stop("relay", "sent far more than asked for"))
    let m
    try { m = JSON.parse(data) } catch { return }
    if (!Array.isArray(m) || m[1] !== a.id) return
    if (m[0] === "EVENT") {
      a.events.push(m[2])
      if (a.events.length > ANSWER_MAX) return end(stop("relay", "sent far more than asked for"))
      a.wait()
    } else if (m[0] === "EOSE") {
      try { ws.send(JSON.stringify(["CLOSE", a.id])) } catch {}
      finish()
    } else if (m[0] === "CLOSED") {
      end(asksSignIn(m[2]) || /\b(?:auth-required|restricted):/i.test(String(m[2])) ? stop("sign-in", "wants a sign-in") : stop("relay", "closed the ask"))
    }
  }
  const conn = {
    /** One REQ -> what came, once the relay said that is all. Rejects otherwise, with what did come in `events`. */
    page: filter => new Promise((ok, no) => {
      if (over) return no(Object.assign(over, { events: [] }))
      const a = ask = { id: `x${++n}`, events: [], size: 0, ok, no, quiet: null, wait() { clearTimeout(a.quiet); a.quiet = setTimeout(() => end(stop("relay", "no answer")), quietMs) } }
      a.wait()
      try { ws.send(JSON.stringify(["REQ", a.id, filter])) } catch { end(stop("relay", "line dropped")) }
    }),
    close() { signal?.removeEventListener("abort", left); end(stop("stopped", "done")) },
  }
  return new Promise((ok, no) => {
    if (signal?.aborted) return no(stop("stopped", "left"))
    const fail = err => { clearTimeout(timer); end(err); signal?.removeEventListener("abort", left); no(over) }
    const timer = setTimeout(() => fail(stop("relay", "no connection")), dialMs)
    signal?.addEventListener("abort", left)
    signal?.addEventListener("abort", () => { clearTimeout(timer); no(stop("stopped", "left")) }, { once: true })
    try { ws = new WS(url) } catch { return fail(stop("relay", "no connection")) }
    ws.onopen = () => { clearTimeout(timer); if (over) { try { ws.close() } catch {} } else ok(conn) }
    ws.onerror = ws.onclose = () => fail(stop("relay", "line dropped"))
    ws.onmessage = e => { if (!over) listen(e.data) }
  })
}

const breathe = () => new Promise(r => setTimeout(r, 0))

/**
 * Reads on from `mark` (dm-extra-state.js), telling `setMark` how far it got. `save(events)` keeps them and resolves to
 * whether every one is kept or settled: the mark never moves past one that isn't. `mayAsk()`: still allowed, asked
 * before every page. Rejects with `why` when it stopped before the end.
 */
export async function readExtraRelay(url, me, { mark, setMark, save, mayAsk = () => true, signal, WS = globalThis.WebSocket, verify = verifyRelayEvent,
  clock = Date.now, dialMs = DIAL_MS, quietMs = QUIET_MS, budgetMs = BUDGET_MS }) {
  const ctl = new AbortController(), leave = () => ctl.abort()
  signal?.addEventListener("abort", leave)
  if (signal?.aborted) leave()
  const budget = setTimeout(leave, budgetMs)
  let conn
  const stopped = () => { if (ctl.signal.aborted) throw stop("stopped", "left") }

  /** Keeps what is signed. One that isn't is no message, so there is nothing to lose. */
  const keep = async events => {
    const signed = []
    for (let i = 0; i < events.length; i++) {
      if (i && i % 50 === 0) await breathe()
      let ok = false
      try { ok = verify(events[i]) } catch {}
      if (ok) signed.push(events[i])
    }
    stopped()
    return !signed.length || save(signed)
  }

  // From `until` (0: the newest) down to `since`, until a page brings nothing new: a relay may send fewer than asked for
  // without saying so, so a short page proves nothing. `at(end)`: how far down everything is kept.
  const down = async (since, until, at) => {
    const seen = new Set()
    let largest = 0
    for (;;) {
      stopped()
      if (!mayAsk()) throw stop("stopped", "not allowed any more")
      const wanted = evs => evs.filter(ev => shaped(ev, me) && ev.created_at >= since && (!until || ev.created_at <= until))
      let got
      try {
        got = await conn.page({ kinds: KINDS, "#p": [me], limit: PAGE, ...(since > 0 ? { since } : {}), ...(until > 0 ? { until } : {}) })
        const mine = got.filter(ev => shaped(ev, me))
        if (oldestFirst(mine)) throw stop("relay", "sent its oldest messages first", got)
        if (until && mine.some(ev => ev.created_at > until)) throw stop("relay", "sent newer ones than asked for", got)
      } catch (e) {
        // What came still arrived; how far this got doesn't move.
        if (e?.events?.length && !ctl.signal.aborted) await keep(wanted(e.events)).catch(() => {})
        throw e
      }
      const page = wanted(got)
      if (!page.length) {
        if (got.length >= JUNK_MAX) throw stop("relay", "sent what wasn't asked for")
        return
      }
      const fresh = page.filter(ev => !seen.has(ev.id) && seen.add(ev.id))
      if (!(await keep(fresh))) throw stop("store", "a message could not be kept")
      const most = mostOfAKind(page)
      if (!fresh.length && most < largest * (1 - OVERLAP)) return // it has room for more, so there is no more
      largest = Math.max(largest, most)
      const end = endOf(page, until) // always further back than this page's own
      if (end < since || end <= 0) return
      until = end
      at(end)
    }
  }

  try {
    conn = await connect(url, { WS, signal: ctl.signal, dialMs, quietMs })
    const now = () => Math.floor(clock() / 1000), start = now(), recent = t => Math.max(t - RECENT, 0)
    let m = { ...mark }
    if (m.through > start || m.top > start) m = { through: 0, at: 0, top: 0, until: 0 } // the clock was ahead then: when it was is unknown
    const at = oldest => { m = { ...m, until: oldest }; setMark(m) }
    if (!m.until) {
      m.top = start
      await down(recent(m.through), 0, at)
    } else {
      // The last read was cut short at `until`: first what is new since it began, then the rest.
      await down(recent(m.top), 0, () => {})
      m.top = start
      setMark(m)
      await down(recent(m.through), m.until, at)
    }
    setMark({ through: m.top, at: now(), top: 0, until: 0 })
  } finally {
    clearTimeout(budget)
    signal?.removeEventListener("abort", leave)
    conn?.close()
  }
}
