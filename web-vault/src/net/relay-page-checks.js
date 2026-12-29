// Finds out what a relay runs, for its page, once a day (relay-page-store.js) and only while someone has that page open.
// Plain requests: no sign-in, no cookies, no referrer, no redirect followed, and never to a relay on Never Connect, this
// machine, a home network or a .fips address. The rules are relay-page.js. A check the browser may not read counts as no
// answer. Apple twin: Services/Groups/RelayPageChecks.swift.
import { cappedJson } from "./capped-body.js"
import { probeUrl } from "./groups-voice.js"
import { isDead, pool, verifyRelayEvent } from "./pool.js"
import { isPublicRelayUrl } from "./public-relay.js"
import { confirmedFeed, feedAddress, feedCandidates, inOrder, listedServices, menuLinks, readersOf, relayHttp, relayInfo } from "./relay-page.js"

const PAGE_BYTES = 2_000_000 // Pyramid's front page lists every member

/** Whether the relay may be asked at all. */
export const mayAsk = relay => isPublicRelayUrl(relay) && !pool.neverConnect(relay) && !isDead(relay)

/** One request, or null when nobody answered (or the browser may not read it). `read(res)` runs within the same time. */
async function ask(url, { accept, method, seconds = 8, fetch = globalThis.fetch, signal, read = () => null } = {}) {
  const ctl = new AbortController(), stop = () => ctl.abort(), t = setTimeout(stop, seconds * 1000)
  signal?.addEventListener("abort", stop)
  try {
    const res = await fetch(url, { ...(method ? { method } : {}), ...(accept ? { headers: { Accept: accept } } : {}), credentials: "omit", redirect: "error", referrerPolicy: "no-referrer", cache: "no-store", signal: ctl.signal })
    return { status: res.status, body: await read(res) }
  } catch { return null } finally { clearTimeout(t); signal?.removeEventListener("abort", stop) }
}

/** At most `max` bytes of the body as text; the rest is dropped. */
async function headText(res, max) {
  const reader = res.body?.getReader?.()
  if (!reader) return (await res.text()).slice(0, max)
  const dec = new TextDecoder()
  let out = "", size = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) return out + dec.decode()
    size += value.byteLength
    out += dec.decode(value, { stream: true })
    if (size >= max) { reader.cancel().catch(() => {}); return out }
  }
}

/** The info page (NIP-11) at `relay`: { info, answered }. */
export async function askInfo(relay, opts) {
  const a = await ask(relay.replace(/^ws/i, "http"), { ...opts, accept: "application/nostr+json", read: cappedJson })
  return { info: a?.status === 200 ? relayInfo(a.body) : null, answered: !!a }
}

/** Everything `relay` runs: { answer: { services, feeds }, complete }. Not complete: a check got no answer, so it is
 *  asked again next time. */
export async function askServices(relay, info, { readers = askReaders, ...opts } = {}) {
  let complete = true
  const got = v => { if (v == null) complete = false; return v }
  const voice = info.nips.includes(29) ? ask(probeUrl({ relay }), opts).then(a => got(a)?.status === 204) : false
  const base = info.isPyramid && relayHttp(relay)
  // Pyramid answers 401 with file storage on and 404 with it off. The iPhone also asks for its X-Reason header, which a
  // browser can't see, so this counts on Pyramid only (Tod 2026-12-26).
  const files = base ? ask(`${base}/upload`, { ...opts, method: "HEAD" }).then(a => got(a)?.status === 401) : false
  let menu = [], feeds = []
  if (base) {
    const page = await ask(`${base}/`, { ...opts, accept: "text/html", seconds: 15, read: res => headText(res, PAGE_BYTES) })
    if (page?.status !== 200) complete = false
    else menu = menuLinks(page.body)
    feeds = await Promise.all(feedCandidates(menu).map(async feed => {
      const own = await askInfo(relay + feed.path, opts)
      if (!own.answered) complete = false
      const on = confirmedFeed(feed, own.info, info)
      return on && { ...on, readers: await readers(feedAddress(feed, relay), opts) }
    }))
  }
  const services = inOrder([...listedServices(info, menu), ...(await voice ? ["voice"] : []), ...(await files ? ["files"] : [])])
  return { answer: { services, feeds: feeds.filter(Boolean) }, complete }
}

/** Who may read the feed at `address`: one read, without signing in. */
function askReaders(address, { signal } = {}) {
  return new Promise(resolve => {
    const end = v => { clearTimeout(t); s.close(); resolve(v) }
    const t = setTimeout(() => end(null), 8000)
    const s = openSocket(address, { onOpen: () => s.ask("rf", [{ kinds: [1], limit: 1 }]), onEnd: (_, why) => end(readersOf(why)), onGone: () => end(null) })
    signal?.addEventListener("abort", () => end(null))
  })
}

/**
 * A connection of the page's own, outside the pool, that never signs in: a relay asking for AUTH is told nothing, so it
 * isn't told who is looking. `onEvent(ev)` only for signed events; `onEnd(sub, why)`: EOSE (`why` null) or CLOSED.
 */
export function openSocket(url, { onOpen, onEvent, onEnd, onGone }, { WS = globalThis.WebSocket, verify = verifyRelayEvent } = {}) {
  let ws, done = false
  const gone = () => { if (!done) { done = true; onGone?.() } }
  try { ws = new WS(url) } catch { queueMicrotask(gone); return { ask() {}, close() { done = true } } }
  ws.onopen = () => { if (!done) onOpen?.() }
  ws.onerror = ws.onclose = gone
  ws.onmessage = e => {
    if (done || typeof e.data !== "string") return
    let m
    try { m = JSON.parse(e.data) } catch { return }
    if (!Array.isArray(m)) return
    if (m[0] === "EVENT") { let ok = false; try { ok = verify(m[2]) } catch {} if (ok) onEvent?.(m[2]) }
    else if (m[0] === "EOSE") onEnd?.(m[1], null)
    else if (m[0] === "CLOSED") onEnd?.(m[1], String(m[2] ?? ""))
  }
  return {
    ask: (sub, filters) => { try { ws.send(JSON.stringify(["REQ", sub, ...filters])) } catch {} },
    close: () => { done = true; try { ws.close() } catch {} },
  }
}
