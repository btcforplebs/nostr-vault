// The media engine (NV 3.5, plan RESEARCH/NV_MEDIA_ENGINE_WEB_PLAN_2026_12_12.md §2): every picture the app downloads
// itself (to draw it small, components/small-image.js) comes through here, once per url. What may load at all is
// net/media-policy.js; this file is how it loads:
// - One copy per url: in memory (ORIGINALS_BYTES, originals ≤ ORIGINAL_MAX_BYTES) and on disk in Cache Storage
//   "nv-media" (CACHE_BYTES in all, each ≤ CACHE_ITEM_BYTES, oldest out first), so a reload doesn't download it again
//   (the HTTP cache misses on nostr.build's `Vary: Origin`). Cleared on sign-out (Logen Q4: 150 MB, cleared then).
// - At most ACTIVE downloads at once, avatars first, then feed photos, then grids, so a fast scroll doesn't start 40.
// - Cancel: a view that wants a url says so (want); when the last one lets go and GRACE_MS passes, an unfinished
//   download stops. A load nobody marked as wanted (the lightbox, tests) always runs to the end.
// - Retry: a 5xx/429 or a network drop tries again after 2 s, 8 s, 30 s, then fails until retry(url) (the "Try again"
//   button) or the browser comes back online. A 404/410 fails at once. A fetch the browser refuses while online is
//   taken as no CORS: the caller draws a plain <img>, as before.
// - sizeOf(url): a HEAD (3 s) for the size before any body is read, once per url per session.

export const ORIGINALS_BYTES = 24 * 1024 * 1024
export const ORIGINAL_MAX_BYTES = 2 * 1024 * 1024
export const CACHE_NAME = "nv-media"
export const CACHE_BYTES = 150 * 1024 * 1024
export const CACHE_ITEM_BYTES = 8 * 1024 * 1024
export const ACTIVE = 6
export const GRACE_MS = 1000
export const RETRY_MS = [2000, 8000, 30000]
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
  index = null; queue.length = 0; running = 0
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
function idx() {
  if (index) return index
  index = new Map()
  try { for (const [u, n, t] of JSON.parse(engineNet.storage()?.getItem(INDEX_KEY) || "[]")) index.set(u, [n, t]) } catch {}
  if (index.size) { const t = setTimeout(() => pruneDisk(), 5000); t?.unref?.() } // once a session (another tab may have added)
  return index
}
function saveIndex() {
  if (saveTimer) return
  saveTimer = setTimeout(() => {
    saveTimer = null
    try { engineNet.storage()?.setItem(INDEX_KEY, JSON.stringify([...idx()].map(([u, [n, t]]) => [u, n, t]))) } catch {}
  }, 2000)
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
  if (!res) { idx().delete(url); saveIndex(); return null }
  idx().get(url)[1] = Date.now(); saveIndex()
  return res.blob()
}
async function toDisk(url, blob) {
  if (blob.size > CACHE_ITEM_BYTES) return
  const c = await openCache()
  if (!c) return
  try {
    await c.put(url, new Response(blob, { headers: { "content-type": blob.type || "application/octet-stream" } }))
    idx().set(url, [blob.size, Date.now()]); saveIndex()
    await pruneDisk(c)
  } catch {}
}
/** Oldest out until the cache is under CACHE_BYTES. Run after each store and once at boot. */
export async function pruneDisk(c) {
  c ??= await openCache()
  if (!c) return
  const all = [...idx()].sort((a, b) => a[1][1] - b[1][1])
  let total = all.reduce((s, [, [n]]) => s + n, 0)
  for (const [u, [n]] of all) {
    if (total <= CACHE_BYTES) break
    await c.delete(u).catch(() => {})
    idx().delete(u); total -= n
  }
  saveIndex()
}
/** Sign-out: the disk copies, the index and the memory copies go. */
export async function clearMediaCache() {
  originals.clear(); originalBytes = 0; index = new Map()
  try { engineNet.storage()?.removeItem(INDEX_KEY) } catch {}
  try { await engineNet.caches()?.delete?.(CACHE_NAME) } catch {}
}

// ---- The queue: ACTIVE at once, lower priority number first ----
const queue = [] // { pri, go }
let running = 0
function slot(pri) {
  if (running < ACTIVE) { running++; return Promise.resolve() }
  return new Promise(go => { queue.push({ pri, go }); queue.sort((a, b) => a.pri - b.pri) })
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
    for (const [u, why] of failed) if (why === "down") failed.delete(u)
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

/** The body as it comes; over `cap` bytes (0 = none) the read stops. */
async function capped(res, cap, stop) {
  if (!cap || !res.body?.getReader) return res.blob()
  const reader = res.body.getReader(), parts = []
  let n = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    n += value.byteLength
    if (n > cap) { stop(); try { await reader.cancel() } catch {} return null }
    parts.push(value)
  }
  return new Blob(parts, { type: res.headers.get("content-type") ?? "" })
}

async function download(url, maxBytes, pri, ctl) {
  const disk = await fromDisk(url).catch(() => null)
  if (disk && (!maxBytes || disk.size <= maxBytes)) { keepInMemory(url, disk); return disk }
  for (let attempt = 0; ; attempt++) {
    if (ctl?.signal.aborted) throw aborted()
    await slot(pri)
    let res
    try {
      res = await engineNet.fetch(url, { mode: "cors", credentials: "omit", referrerPolicy: "no-referrer", signal: ctl?.signal })
      if (res.ok) {
        const length = Number(res.headers?.get?.("content-length"))
        if (maxBytes && length > maxBytes) { ctl?.abort(); throw new TooBig(length) }
        const blob = await capped(res, maxBytes, () => ctl?.abort())
        if (!blob) throw new TooBig(-1)
        keepInMemory(url, blob)
        toDisk(url, blob)
        return blob
      }
    } catch (err) {
      if (err instanceof TooBig || err?.name === "AbortError") throw err
      // Refused while online: no CORS (a retry would be refused again). Offline: wait and try again.
      if (engineNet.online()) throw new NoCors()
      res = null
    } finally { free() }
    const status = res?.status ?? 0
    if (status === 404 || status === 410) throw Object.assign(new Error(`HTTP ${status}`), { why: "gone" })
    if (status && status < 500 && status !== 429) throw Object.assign(new Error(`HTTP ${status}`), { why: "gone" })
    if (attempt >= engineNet.retryMs.length) throw Object.assign(new Error(status ? `HTTP ${status}` : "offline"), { why: "down" })
    await sleepOrStop(engineNet.retryMs[attempt], ctl?.signal)
  }
}

/**
 * `url`'s bytes, downloaded once while kept. `maxBytes`: over it, rejects with TooBig before (or while) the body comes.
 * `pri`: 0 avatars, 1 feed, 2 grids. Rejects: TooBig, NoCors, an AbortError (every view let go), or a failure (again
 * without asking until retry()).
 */
export function loadOriginal(url, { maxBytes = 0, pri = 1 } = {}) {
  const kept = originals.get(url)
  if (kept && (!maxBytes || kept.size <= maxBytes)) { originals.delete(url); originals.set(url, kept); return Promise.resolve(kept) }
  const why = failed.get(url)
  if (why === "nocors") return Promise.reject(new NoCors())
  if (why) return Promise.reject(Object.assign(new Error("failed before"), { why }))
  if (maxBytes && big.has(url)) { const n = big.get(url); if (n < 0 || n > maxBytes) return Promise.reject(new TooBig(n)) }
  const key = maxBytes ? `${maxBytes}|${url}` : url
  let job = jobs.get(key)
  if (!job) {
    const ctl = typeof AbortController === "function" ? new AbortController() : null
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
