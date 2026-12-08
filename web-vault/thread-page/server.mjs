// The public post page's server: GET /thread/<nevent|note|naddr> -> the post and its replies as HTML (page.js), read
// from public relays (fetch.js). GET /p/<npub> -> the profile page (profile-page.js), from the same relays. GET /g/<naddr|host'id>[?code=] -> the group page (group-page.js), from the group's own relay. nginx proxies /thread/ here (website/nginx.conf); run it with `npm run thread`.
// Pages are kept in memory for a while, so a link pasted into a busy chat costs the relays one read. The relays are
// kept connected between pages (one pool for the service), and a read never waits on the slowest of them
// (relay-read.js): a cold link was 7.2 s, two rounds held to the full timeout by a relay that never answers.
// A browser is sent on into the web app (page.js appLink); the page itself is for link previews.
import http from "node:http"
import { SimplePool } from "nostr-tools/pool"
import { parseTarget, renderMissing, renderPost, replyList } from "./page.js"
import { loadProfile, loadThread, safeRelay, READ_RELAYS, PROFILE_RELAYS } from "./fetch.js"
import { parseProfileTarget, renderProfile, renderProfileMissing } from "./profile-page.js"
import { relayRead } from "./relay-read.js"
import { loadGroup, parseGroupTarget, renderGroup, renderGroupMissing, withRelayKey, KNOWN_GROUP_RELAYS } from "./group-page.js"
import { pinnedWebSocket } from "./pinned-socket.js"

const PORT = Number(process.env.PORT || 8790)
const WAIT_MS = Number(process.env.THREAD_WAIT_MS || 3500) // per relay read; chat unfurlers give up after ~5-10 s
const FOUND_TTL = 10 * 60_000, MISSING_TTL = 60_000, MAX_CACHED = 500

/** Node 22's WebSocket fires "error" from inside close() when the socket was reset during the handshake, and
 *  nostr-tools calls close() from its onerror, so the two call each other until the stack overflows (RangeError) and
 *  the service restarts. Later Node versions don't. Here a second close() on the same socket does nothing. */
export function closeOnce(Base) {
  return class extends Base {
    #closing = false
    close(...args) {
      if (this.#closing) return
      this.#closing = true
      super.close(...args)
    }
  }
}

/** The service's own relays by host name: dialled as their name resolves. Any other host is dialled only at an address
 *  relay-gate.js checked (pinned-socket.js). */
export const KNOWN_HOSTS = [...new Set([...READ_RELAYS, ...PROFILE_RELAYS, ...KNOWN_GROUP_RELAYS].map(u => new URL(u).hostname))]
export const newPool = (Base = pinnedWebSocket({ known: KNOWN_HOSTS })) => new SimplePool({ websocketImplementation: closeOnce(Base) })

// One pool for the service, so a page doesn't pay a TLS handshake per relay; SimplePool reconnects a dropped relay.
let shared = null
const pool = () => (shared ??= newPool())
/** A page read through relay-read.js on the shared pool: each relay asked on its own, ending early. */
export const pageQuery = (p = pool()) => (relays, filter, opts = {}) =>
  relayRead((url, f, h) => p.subscribeMany([url], f, { ...h, maxWait: opts.maxWait ?? WAIT_MS }), relays, filter, { maxWait: WAIT_MS, ...opts })

/** Pages being built at once, at most; past it a new address gets a 503 (each build dials several relays, so
 *  without a cap every unique link is a fan-out anyone can ask for). */
export const MAX_INFLIGHT = Number(process.env.THREAD_MAX_INFLIGHT || 32)

async function build(code) {
  const target = parseTarget(code)
  if (!target) return { status: 404, html: renderMissing({ code, valid: false }), ttl: FOUND_TTL }
  const { post, events, profiles } = await loadThread(target, pageQuery())
  if (!post) return { status: 404, html: renderMissing({ code, valid: true }), ttl: MISSING_TTL }
  return { status: 200, html: renderPost({ post, replies: replyList(post, events), profiles, code, hints: (target.relays ?? []).map(safeRelay).filter(Boolean) }), ttl: FOUND_TTL }
}

/** A profile page. One that no relay had a kind 0 for is still a working page (its link opens the app on that key),
 *  so it is a 200, kept for the shorter time. */
async function buildProfile(code) {
  const target = parseProfileTarget(code)
  if (!target) return { status: 404, html: renderProfileMissing({ code }), ttl: FOUND_TTL }
  const profile = await loadProfile(target, pageQuery())
  return { status: 200, html: renderProfile({ target, profile }), ttl: profile ? FOUND_TTL : MISSING_TTL }
}

/** A group's read (/g/, group-page.js), for the group `target` names: its relay's key and its 39000. The invite code
 *  isn't part of it (the page is drawn per request with it), so the same group under any code or spelling is one read.
 *  A group whose relay didn't answer still gets a working page (its buttons open the group), kept for the shorter time. */
async function buildGroup(target) {
  const withKey = await withRelayKey(target)
  const metadata = await loadGroup(withKey, pageQuery())
  return { status: 200, target: withKey, metadata, ttl: metadata ? FOUND_TTL : MISSING_TTL }
}

/** The page cache. `builders`: { thread, p, g } (code or group target) -> { status, ttl, html | target+metadata }.
 *  `pageFor(key, arg)`: the cached page for `key` ("thread:<code>", "p:<code>" or "g:<group>"), or a build of it;
 *  null when MAX_INFLIGHT builds are already running and this key isn't one of them. */
export function createPages(builders, { maxInflight = MAX_INFLIGHT, maxCached = MAX_CACHED } = {}) {
  const cache = new Map() // key -> { at, ttl, status, ... }
  const inflight = new Map() // key -> Promise
  return function pageFor(key, arg) {
    const hit = cache.get(key)
    if (hit && Date.now() - hit.at < hit.ttl) return Promise.resolve(hit)
    if (!inflight.has(key)) {
      if (inflight.size >= maxInflight) return null
      const route = key.slice(0, key.indexOf(":"))
      inflight.set(key, Promise.resolve().then(() => builders[route](arg)).then(r => {
        cache.delete(key)
        cache.set(key, { ...r, at: Date.now() })
        if (cache.size > maxCached) cache.delete(cache.keys().next().value)
        return cache.get(key)
      }).finally(() => inflight.delete(key)))
    }
    return inflight.get(key)
  }
}

const pageFor = createPages({ thread: build, p: buildProfile, g: buildGroup })

/** The request's page key and its build argument, or null for a path that isn't a page. A /g/ path that isn't a group
 *  is `{ missingGroup }`: the not-a-group page, drawn without a read. */
export function routeOf(pathname, searchParams) {
  // /g/ also takes `host'id`, percent-encoded or not, and an invite ?code= (group-page.js).
  const g = /^\/g\/([A-Za-z0-9:%'._-]{1,2000})\/?$/.exec(pathname)
  if (g) {
    const target = parseGroupTarget(g[1], (searchParams.get("code") ?? "").slice(0, 64))
    if (!target) return { missingGroup: g[1] }
    const { code, ...group } = target
    return { key: `g:${group.ref.relay}'${group.ref.id}'${group.relayPk}`, arg: group, code }
  }
  const m = /^\/(thread|p)\/([A-Za-z0-9:]{1,2000})\/?$/.exec(pathname)
  if (!m) return null
  const code = m[2].replace(/^nostr:/i, "")
  return { key: `${m[1]}:${code}`, arg: code }
}

const server = http.createServer(async (req, res) => {
  const { pathname, searchParams } = new URL(req.url, "http://x")
  if (req.method !== "GET" && req.method !== "HEAD") { res.writeHead(405, { Allow: "GET, HEAD" }); return res.end() }
  const route = routeOf(pathname, searchParams)
  if (!route) { res.writeHead(404, { "Content-Type": "text/plain" }); return res.end("not found") }
  try {
    let page
    if (route.missingGroup) page = { status: 404, html: renderGroupMissing({ code: route.missingGroup }) }
    else {
      const pending = pageFor(route.key, route.arg)
      if (!pending) { res.writeHead(503, { "Content-Type": "text/plain", "Retry-After": "5" }); return res.end("busy, try again") }
      page = await pending
      if (!page.html) page = { status: page.status, html: renderGroup({ target: { ...page.target, code: route.code }, metadata: page.metadata }) }
    }
    res.writeHead(page.status, {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": page.status === 200 ? "public, max-age=300" : "public, max-age=60",
      "Content-Length": Buffer.byteLength(page.html),
    })
    res.end(req.method === "HEAD" ? undefined : page.html)
  } catch (err) {
    console.error("thread page:", err)
    res.writeHead(502, { "Content-Type": "text/plain" })
    res.end("relays unavailable")
  }
})

if (!process.env.THREAD_PAGE_NO_LISTEN) {
  server.listen(PORT, () => console.log(`thread pages on http://localhost:${PORT}/thread/<nevent> /p/<npub> and /g/<naddr>`))
}
