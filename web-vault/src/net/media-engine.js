// The media engine (NV 3.5, plan RESEARCH/NV_MEDIA_ENGINE_WEB_PLAN_2026_12_12.md §2): every picture the app downloads
// itself (to draw it small, components/small-image.js) comes through here, once per url. What may load at all is
// net/media-policy.js; this file is how it loads:
// - One copy per url: in memory (ORIGINALS_BYTES, originals ≤ ORIGINAL_MAX_BYTES) and on disk in Cache Storage
//   "nv-media" (CACHE_BYTES in all, each ≤ CACHE_ITEM_BYTES, oldest out first), so a reload doesn't download it again
//   (the HTTP cache misses on nostr.build's `Vary: Origin`). Cleared on sign-out (Logen Q4: 150 MB, cleared then).
//   The index is saved right after each store and merged with what other tabs saved; once a session, copies the index
//   doesn't know are deleted, so nothing on disk goes uncounted. A sign-out (here or in another tab) stops every
//   download, and one that finishes after it is not kept.
// - At most ACTIVE downloads at once, avatars first, then feed photos, then grids, so a fast scroll doesn't start 40.
// - Cancel: a view that wants a url says so (want); when the last one lets go and GRACE_MS passes, an unfinished
//   download stops. A load nobody marked as wanted (the lightbox, tests) always runs to the end.
// - Retry: a 5xx/408/429, a network drop or a server that goes quiet (no answer in HEADERS_MS, or no bytes for
//   IDLE_MS) tries again after 2 s, 8 s, 30 s, then fails until retry(url) (the "Try again" button) or the browser
//   comes back online. Other 4xx fail at once. A fetch refused while online is no CORS only when a no-cors HEAD to the
//   same url gets through (the caller then draws a plain <img>, as before); otherwise it's a network drop.
// - sizeOf(url): a HEAD (3 s) for the size before any body is read, once per url per session.
import { meshHost } from "./mesh-host.js"

export const ORIGINALS_BYTES = 24 * 1024 * 1024
export const ORIGINAL_MAX_BYTES = 2 * 1024 * 1024
export const CACHE_NAME = "nv-media"
export const CACHE_BYTES = 150 * 1024 * 1024
export const CACHE_ITEM_BYTES = 8 * 1024 * 1024
export const ACTIVE = 6
export const GRACE_MS = 1000
export const RETRY_MS = [2000, 8000, 30000]
export const HEADERS_MS = 15000
export const IDLE_MS = 10000
export const PROBE_MS = 5000
const INDEX_KEY = "nv-media.index"
const FAILED_MAX = 2000

/** A capped load stopped: `size` the original's bytes, or -1 when the server didn't say. */
export class TooBig extends Error { constructor(size) { super("over the cap"); this.size = size } }
/** The server refused a cross-origin read: draw the url with a plain <img>. */
export class NoCors extends Error { constructor() { super("no CORS") } }
const aborted = () => Object.assign(new Error("stopped"), { name: "AbortError" })

/** Tests swap these. */
export const engineNet = {
  fetch: (...a) => globalThis.fetch(...a),
  caches: () => globalThis.caches,
  storage: () => globalThis.localStorage,
  online: () => globalThis.navigator?.onLine !== false,
  wait: ms => new Promise(r => setTimeout(r, ms)),
  retryMs: RETRY_MS,
  headersMs: HEADERS_MS,
  idleMs: IDLE_MS,
  probeMs: PROBE_MS,
}
const controller = () => (typeof AbortController === "function" ? new AbortController() : null)
/** `signal` aborting aborts `ctl` too. -> stop following */
function follow(signal, ctl) {
  if (!signal || !ctl) return () => {}
  const f = () => ctl.abort()
  if (signal.aborted) f(); else signal.addEventListener?.("abort", f, { once: true })
  return () => signal.removeEventListener?.("abort", f)
}

const originals = new Map() // url -> Blob (memory)
let originalBytes = 0
const jobs = new Map() // key -> { promise, ctl, wanted, refs }
const wants = new Map() // url -> count of views that want it now
const failed = new Map() // url -> "gone" | "nocors" | "down"
const big = new Map() // url -> size over a cap (-1 unknown)
const sizes = new Map() // url -> Promise<bytes | undefined> (HEAD)
const changed = new Set() // listeners: (url) => void, on retry / online

export function resetMediaEngine() {
  originals.clear(); originalBytes = 0; jobs.clear(); wants.clear(); failed.clear(); big.clear(); sizes.clear()
  if (saveTimer) clearTimeout(saveTimer)
  index = null; saveTimer = null; dropped.clear(); queue.length = 0; running = 0
}

function keepInMemory(url, blob) {
  if (blob.size > ORIGINAL_MAX_BYTES || originals.has(url)) return
  originals.set(url, blob)
  originalBytes += blob.size
  while (originalBytes > ORIGINALS_BYTES && originals.size) {
    const [k, b] = originals.entries().next().value
    originals.delete(k)
    originalBytes -= b.size
  }
}

// ---- Disk: Cache Storage + an index (url -> [bytes, last used]) in localStorage, pruned oldest first ----
let index = null, saveTimer = null
let gen = 0 // goes up at sign-out: work started before it keeps nothing
const dropped = new Set() // urls this tab took out since its last save (so the merge doesn't bring them back)
function readStored() {
  const m = new Map()
  try { for (const [u, n, t] of JSON.parse(engineNet.storage()?.getItem(INDEX_KEY) || "[]")) m.set(u, [n, t]) } catch {}
  return m
}
function idx() {
  if (index) return index
  index = readStored()
  const t = setTimeout(() => tidyDisk(), 5000); t?.unref?.() // once a session
  return index
}
/** Save now: merged with what other tabs saved since, so neither drops the other's copies. */
function writeIndex() {
  if (saveTimer) { clearTimeout(saveTimer); saveTimer = null }
  const mine = idx()
  for (const [u, e] of readStored()) {
    if (dropped.has(u)) continue
    const m = mine.get(u)
    if (!m) mine.set(u, e); else if (e[1] > m[1]) m[1] = e[1]
  }
  dropped.clear()
  try { engineNet.storage()?.setItem(INDEX_KEY, JSON.stringify([...mine].map(([u, [n, t]]) => [u, n, t]))) } catch {}
}
/** Save soon (last-used times). */
function saveIndex() {
  if (saveTimer) return
  const g = gen
  saveTimer = setTimeout(() => { saveTimer = null; if (g === gen) writeIndex() }, 2000)
}
function forget(url) { idx().delete(url); dropped.add(url) }
if (typeof globalThis.addEventListener === "function") {
  globalThis.addEventListener("pagehide", () => { if (saveTimer) writeIndex() })
  // Another tab signed out (it removes the index): stop here too.
  globalThis.addEventListener("storage", e => { if (e.key === null || (e.key === INDEX_KEY && e.newValue === null)) stopAll() })
}
async function openCache() {
  const c = engineNet.caches()
  if (!c?.open) return null
  try { return await c.open(CACHE_NAME) } catch { return null }
}
async function fromDisk(url) {
  if (!idx().has(url)) return null
  const c = await openCache()
  const res = c && await c.match(url).catch(() => null)
  if (!res) { forget(url); saveIndex(); return null }
  const e = idx().get(url)
  if (e) e[1] = Date.now()
  saveIndex()
  return res.blob()
}
async function toDisk(url, blob, g) {
  if (blob.size > CACHE_ITEM_BYTES || g !== gen) return
  const c = await openCache()
  if (!c || g !== gen) return
  idx().set(url, [blob.size, Date.now()]); dropped.delete(url) // before the put: a tidy running meanwhile keeps it
  try {
    await c.put(url, new Response(blob, { headers: { "content-type": blob.type || "application/octet-stream" } }))
  } catch { if (g === gen) { forget(url); writeIndex() } return }
  if (g !== gen) { await c.delete(url).catch(() => {}); return } // signed out while it was being written
  writeIndex()
  await pruneDisk(c).catch(() => {})
}
const href = u => { try { return new URL(u).href } catch { return String(u) } }
/** Once a session: copies on disk the index doesn't know (a reload before a save, an old tab) go, then the prune. */
export async function tidyDisk() {
  const g = gen, c0 = engineNet.caches()
  if (!c0?.open) return
  try { if (c0.has && !(await c0.has(CACHE_NAME))) return } catch { return }
  const c = await openCache()
  if (!c?.keys || g !== gen) return
  let keys
  try { keys = await c.keys() } catch { return }
  if (g !== gen) return
  const known = new Set([...readStored().keys(), ...idx().keys()].map(href))
  for (const r of keys) {
    if (g !== gen) return
    if (!known.has(href(r?.url ?? r))) await c.delete(r).catch(() => {})
  }
  await pruneDisk(c).catch(() => {})
}
/** Oldest out until the cache is under CACHE_BYTES. Run after each store and once at boot. */
export async function pruneDisk(c) {
  c ??= await openCache()
  if (!c) return
  const all = [...idx()].sort((a, b) => a[1][1] - b[1][1])
  let total = all.reduce((s, [, [n]]) => s + n, 0)
  if (total <= CACHE_BYTES) return
  for (const [u, [n]] of all) {
    if (total <= CACHE_BYTES) break
    await c.delete(u).catch(() => {})
    forget(u); total -= n
  }
  writeIndex()
}
/** Stop every download and pending save; nothing started before this keeps a copy. */
function stopAll() {
  gen++
  for (const j of jobs.values()) j.ctl?.abort()
  jobs.clear()
  if (saveTimer) { clearTimeout(saveTimer); saveTimer = null }
  originals.clear(); originalBytes = 0; index = new Map(); dropped.clear()
}
/** Sign-out: every download stops, and the disk copies, the index and the memory copies go. */
export async function clearMediaCache() {
  stopAll()
  try { engineNet.storage()?.removeItem(INDEX_KEY) } catch {}
  try { await engineNet.caches()?.delete?.(CACHE_NAME) } catch {}
}

// ---- The queue: ACTIVE at once, lower priority number first ----
const queue = [] // { pri, go }
let running = 0
/** A download slot; a job stopped while it waits leaves the queue (rejects AbortError). */
function slot(pri, signal) {
  if (signal?.aborted) return Promise.reject(aborted())
  if (running < ACTIVE) { running++; return Promise.resolve() }
  return new Promise((go, no) => {
    const off = () => { const i = queue.indexOf(e); if (i >= 0) queue.splice(i, 1); no(aborted()) }
    const e = { pri, go: () => { signal?.removeEventListener?.("abort", off); go() } }
    signal?.addEventListener?.("abort", off, { once: true })
    queue.push(e); queue.sort((a, b) => a.pri - b.pri)
  })
}
function free() {
  const next = queue.shift()
  if (next) next.go(); else running--
}

// ---- Wanting a url (cancel) ----
/** A view wants `url` now (on screen or near it). -> let go. The last let-go stops an unfinished download. */
export function want(url) {
  wants.set(url, (wants.get(url) ?? 0) + 1)
  let done = false
  return () => {
    if (done) return
    done = true
    const n = (wants.get(url) ?? 1) - 1
    if (n > 0) { wants.set(url, n); return }
    wants.delete(url)
    setTimeout(() => {
      if (wants.get(url)) return
      for (const [k, j] of jobs) if (j.url === url && j.wanted) j.ctl?.abort()
    }, GRACE_MS)
  }
}

/** The "Try again" button: forget the failure and tell the views showing it. */
export function retry(url) {
  failed.delete(url)
  for (const f of [...changed]) { try { f(url) } catch {} }
}
/** `f(url)` runs when a failed url may be tried again (retry, or the browser back online: url null). -> unsubscribe */
export function onRetry(f) { changed.add(f); return () => changed.delete(f) }
if (typeof globalThis.addEventListener === "function") {
  globalThis.addEventListener("online", () => {
    for (const [u, why] of failed) if (why === "down" || why === "nocors") failed.delete(u) // a new network: ask again
    for (const f of [...changed]) { try { f(null) } catch {} }
  })
}
/** Why `url` failed last: "gone" (404/410), "nocors", "down" (gave up retrying), or undefined. */
export const failedWhy = url => failed.get(url)

// ---- Loading ----
const sleepOrStop = (ms, signal) => new Promise((res, rej) => {
  if (signal?.aborted) return rej(aborted())
  engineNet.wait(ms).then(res)
  signal?.addEventListener?.("abort", () => rej(aborted()), { once: true })
})

/** The body as it comes; over `cap` bytes (0 = none) the read stops. `tick()` before each read (the idle timer). */
async function capped(res, cap, stop, tick) {
  tick()
  if (!res.body?.getReader) return res.blob()
  const reader = res.body.getReader(), parts = []
  let n = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    tick()
    n += value.byteLength
    if (cap && n > cap) { stop(); try { await reader.cancel() } catch {} return null }
    parts.push(value)
  }
  return new Blob(parts, { type: res.headers.get("content-type") ?? "" })
}

/** After a TypeError while online: does a no-cors HEAD get through? Yes = the server is there but refuses CORS. */
async function reachable(url, signal) {
  const c = controller(), unfollow = follow(signal, c)
  const t = setTimeout(() => c?.abort(), engineNet.probeMs)
  try {
    await engineNet.fetch(url, { method: "HEAD", mode: "no-cors", credentials: "omit", referrerPolicy: "no-referrer", signal: c?.signal })
    return !signal?.aborted
  } catch { return false } finally { clearTimeout(t); unfollow() }
}

async function download(url, maxBytes, pri, ctl) {
  if (meshHost(url)) throw new Error("a .fips address is never loaded") // its name would go to DNS (mesh-host.js)
  const g = gen
  const disk = await fromDisk(url).catch(() => null)
  if (disk && maxBytes && disk.size > maxBytes) throw new TooBig(disk.size)
  if (disk) { if (g === gen) keepInMemory(url, disk); return disk }
  for (let attempt = 0; ; attempt++) {
    if (ctl?.signal.aborted) throw aborted()
    await slot(pri, ctl?.signal)
    // This attempt's own stop: the job's stop, or the server going quiet (then it counts as down and is retried).
    const att = controller(), unfollow = follow(ctl?.signal, att)
    let timer, quiet = false, res
    const arm = ms => { clearTimeout(timer); timer = setTimeout(() => { quiet = true; att?.abort() }, ms) }
    try {
      arm(engineNet.headersMs)
      res = await engineNet.fetch(url, { mode: "cors", credentials: "omit", referrerPolicy: "no-referrer", signal: att?.signal ?? ctl?.signal })
      if (res.ok) {
        const length = Number(res.headers?.get?.("content-length"))
        if (maxBytes && length > maxBytes) { att?.abort(); throw new TooBig(length) }
        const blob = await capped(res, maxBytes, () => att?.abort(), () => arm(engineNet.idleMs))
        if (!blob) throw new TooBig(-1)
        if (quiet || ctl?.signal.aborted) throw aborted()
        if (g === gen) { keepInMemory(url, blob); toDisk(url, blob, g) }
        return blob
      }
    } catch (err) {
      if (err instanceof TooBig) throw err
      if (ctl?.signal.aborted) throw aborted()
      if (quiet) res = null // went quiet: down, try again
      else if (err?.name === "AbortError") throw err
      else {
        // A refused CORS read and a network drop both come as a TypeError; only a no-cors probe tells them apart.
        // Once the headers came back (res set), CORS has passed: a failure while the body comes is the network.
        if (!res && engineNet.online() && await reachable(url, ctl?.signal)) throw new NoCors()
        res = null
      }
    } finally { clearTimeout(timer); unfollow(); free() }
    const status = res?.status ?? 0
    if (status && status < 500 && status !== 429 && status !== 408) throw Object.assign(new Error(`HTTP ${status}`), { why: "gone" })
    if (attempt >= engineNet.retryMs.length) throw Object.assign(new Error(status ? `HTTP ${status}` : "offline"), { why: "down" })
    await sleepOrStop(engineNet.retryMs[attempt], ctl?.signal)
  }
}

/** The most any one original may read when its caller sets no cap (a grid photo, a tapped original): a page tab
 *  holds the whole body in memory, so a huge or endless file must stop somewhere. */
export const HARD_CAP_BYTES = 25_000_000

/**
 * `url`'s bytes, downloaded once while kept. `maxBytes`: over it, rejects with TooBig before (or while) the body comes;
 * 0 means HARD_CAP_BYTES.
 * `pri`: 0 avatars, 1 feed, 2 grids. Rejects: TooBig, NoCors, an AbortError (every view let go), or a failure (again
 * without asking until retry()).
 */
export function loadOriginal(url, { maxBytes = 0, pri = 1 } = {}) {
  if (!(maxBytes > 0)) maxBytes = HARD_CAP_BYTES
  const kept = originals.get(url)
  if (kept && (!maxBytes || kept.size <= maxBytes)) { originals.delete(url); originals.set(url, kept); return Promise.resolve(kept) }
  const why = failed.get(url)
  if (why === "nocors") return Promise.reject(new NoCors())
  if (why) return Promise.reject(Object.assign(new Error("failed before"), { why }))
  if (maxBytes && big.has(url)) { const n = big.get(url); if (n < 0 || n > maxBytes) return Promise.reject(new TooBig(n)) }
  const key = maxBytes ? `${maxBytes}|${url}` : url
  let job = jobs.get(key)
  if (job?.ctl?.signal.aborted) { jobs.delete(key); job = null } // stopping: a view that came back starts afresh
  if (!job) {
    const ctl = controller()
    job = { url, ctl, wanted: (wants.get(url) ?? 0) > 0 }
    job.promise = download(url, maxBytes, pri, ctl).catch(err => {
      if (err instanceof TooBig) { if (big.size >= FAILED_MAX) big.clear(); big.set(url, err.size) }
      else if (err instanceof NoCors) failed.set(url, "nocors")
      else if (err?.name !== "AbortError") { if (failed.size >= FAILED_MAX) failed.clear(); failed.set(url, err?.why ?? "down") }
      throw err
    }).finally(() => { if (jobs.get(key) === job) jobs.delete(key) })
    jobs.set(key, job)
  } else if ((wants.get(url) ?? 0) > 0) job.wanted = true
  return job.promise
}

/** The size in bytes from a HEAD (3 s), or undefined when the server doesn't say or can't be read. Once per url. */
export function sizeOf(url, { timeoutMs = 3000 } = {}) {
  if (meshHost(url)) return Promise.resolve(undefined)
  if (!sizes.has(url)) {
    sizes.set(url, (async () => {
      const ctl = typeof AbortController === "function" ? new AbortController() : null
      const t = setTimeout(() => ctl?.abort(), timeoutMs)
      try {
        const res = await engineNet.fetch(url, { method: "HEAD", mode: "cors", credentials: "omit", referrerPolicy: "no-referrer", signal: ctl?.signal })
        const n = Number(res.headers?.get?.("content-length"))
        return res.ok && n > 0 ? n : undefined
      } catch { return undefined } finally { clearTimeout(t) }
    })())
  }
  return sizes.get(url)
}
