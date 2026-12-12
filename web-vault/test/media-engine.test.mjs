// The media engine (net/media-engine.js): one download per url, cancel when no view wants it, retry with backoff,
// the disk cache and its sign-out clear.
import test from "node:test"
import assert from "node:assert/strict"
const E = await import("../src/net/media-engine.js")
const { engineNet, loadOriginal, resetMediaEngine, want, retry, failedWhy, NoCors, TooBig, clearMediaCache, sizeOf } = E

const res = (status, bytes = 10, type = "image/png") => ({ ok: status >= 200 && status < 300, status,
  headers: { get: k => (k === "content-length" ? String(bytes) : k === "content-type" ? type : null) },
  blob: async () => new Blob([new Uint8Array(bytes)], { type }) })
const saved = { ...engineNet }
const reset = () => { Object.assign(engineNet, saved, { wait: async () => {}, caches: () => undefined, storage: () => undefined }); resetMediaEngine() }

test("one download per url, kept for the next ask", async () => {
  reset(); let n = 0
  engineNet.fetch = async () => { n++; return res(200) }
  const [a, b] = await Promise.all([loadOriginal("https://h/a.png"), loadOriginal("https://h/a.png")])
  assert.equal(a, b); await loadOriginal("https://h/a.png"); assert.equal(n, 1)
})

test("5xx retries 2/8/30 s then fails until Try again; 404 fails at once", async () => {
  reset(); const waits = []; let n = 0
  engineNet.wait = async ms => { waits.push(ms) }
  engineNet.fetch = async url => { n++; return url.endsWith("404.png") ? res(404) : res(503) }
  await assert.rejects(loadOriginal("https://h/down.png"))
  assert.deepEqual(waits, [2000, 8000, 30000]); assert.equal(n, 4); assert.equal(failedWhy("https://h/down.png"), "down")
  await assert.rejects(loadOriginal("https://h/down.png")); assert.equal(n, 4)
  engineNet.fetch = async () => { n++; return res(200) }
  retry("https://h/down.png"); await loadOriginal("https://h/down.png"); assert.equal(n, 5)
  engineNet.fetch = async () => { n++; return res(404) }
  await assert.rejects(loadOriginal("https://h/404.png")); assert.equal(n, 6); assert.equal(failedWhy("https://h/404.png"), "gone")
})

test("refused while online is no CORS (not retried); offline waits and tries again", async () => {
  reset(); let n = 0
  engineNet.fetch = async () => { n++; throw new TypeError("Failed to fetch") }
  await assert.rejects(loadOriginal("https://h/cors.png"), NoCors); assert.equal(n, 1)
  let online = false
  engineNet.online = () => online
  let first = true
  engineNet.wait = async () => { online = true }
  engineNet.fetch = async () => { n++; if (first) { first = false; throw new TypeError("offline") } return res(200) }
  assert.equal((await loadOriginal("https://h/off.png")).size, 10); assert.equal(n, 3)
})

test("cap: over it rejects with TooBig and is remembered", async () => {
  reset(); let n = 0
  engineNet.fetch = async () => { n++; return res(200, 2_000_000) }
  await assert.rejects(loadOriginal("https://h/big.jpg", { maxBytes: 1_000_000 }), TooBig)
  await assert.rejects(loadOriginal("https://h/big.jpg", { maxBytes: 1_000_000 }), TooBig); assert.equal(n, 1)
})

test("the last view letting go stops an unfinished download; an unwanted one runs on", async () => {
  reset()
  engineNet.fetch = (url, init) => new Promise((ok, no) => init.signal.addEventListener("abort", () => no(Object.assign(new Error("x"), { name: "AbortError" }))))
  const drop1 = want("https://h/slow.png"), drop2 = want("https://h/slow.png")
  const p = loadOriginal("https://h/slow.png")
  drop1(); drop2()
  await assert.rejects(p, e => e.name === "AbortError")
  assert.equal(failedWhy("https://h/slow.png"), undefined) // stopped is not failed
})

test("at most 6 at once, the rest queued (avatars first)", async () => {
  reset(); let live = 0, peak = 0; const order = []; const gates = []
  engineNet.fetch = url => { live++; peak = Math.max(peak, live); order.push(url); return new Promise(ok => gates.push(() => { live--; ok(res(200)) })) }
  const ps = []
  for (let i = 0; i < 8; i++) ps.push(loadOriginal(`https://h/g${i}.png`, { pri: 2 }))
  ps.push(loadOriginal("https://h/face.png", { pri: 0 }))
  await new Promise(r => setTimeout(r, 0))
  assert.equal(peak, 6)
  gates.shift()()
  await new Promise(r => setTimeout(r, 0))
  assert.equal(order[6], "https://h/face.png")
  while (gates.length) { gates.shift()(); await new Promise(r => setTimeout(r, 0)) }
  await Promise.all(ps); assert.equal(peak, 6)
})

test("disk: a stored original comes back after a reload; sign-out clears it", async () => {
  reset()
  const store = new Map(), kv = new Map()
  const cache = { match: async u => store.get(u), put: async (u, r) => store.set(u, r), delete: async u => store.delete(u) }
  let deleted = false
  engineNet.caches = () => ({ open: async () => cache, delete: async () => { deleted = true; store.clear(); return true } })
  engineNet.storage = () => ({ getItem: k => kv.get(k) ?? null, setItem: (k, v) => kv.set(k, v), removeItem: k => kv.delete(k) })
  let n = 0
  engineNet.fetch = async () => { n++; return res(200) }
  await loadOriginal("https://h/keep.png")
  await new Promise(r => setTimeout(r, 10))
  assert.ok(store.has("https://h/keep.png"))
  resetMediaEngine() // a reload: memory gone, the index re-read
  kv.set("nv-media.index", JSON.stringify([["https://h/keep.png", 10, Date.now()]]))
  await loadOriginal("https://h/keep.png"); assert.equal(n, 1)
  await clearMediaCache(); assert.ok(deleted); assert.equal(kv.has("nv-media.index"), false)
})

test("sizeOf: a HEAD once per url", async () => {
  reset(); let n = 0
  engineNet.fetch = async (u, init) => { n++; assert.equal(init.method, "HEAD"); return res(200, 12_345_678) }
  assert.equal(await sizeOf("https://h/v.mp4"), 12_345_678); assert.equal(await sizeOf("https://h/v.mp4"), 12_345_678); assert.equal(n, 1)
  engineNet.fetch = async () => { throw new TypeError("cors") }
  assert.equal(await sizeOf("https://h/x.mp4"), undefined)
})
