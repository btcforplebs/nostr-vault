// The media engine (net/media-engine.js): one download per url, cancel when no view wants it, retry with backoff,
// the disk cache and its sign-out clear.
import test from "node:test"
import assert from "node:assert/strict"
const E = await import("../src/net/media-engine.js")
const { engineNet, loadOriginal, resetMediaEngine, want, retry, failedWhy, NoCors, TooBig, clearMediaCache, sizeOf, HARD_CAP_BYTES } = E

const res = (status, bytes = 10, type = "image/png") => ({ ok: status >= 200 && status < 300, status,
  headers: { get: k => (k === "content-length" ? String(bytes) : k === "content-type" ? type : null) },
  blob: async () => new Blob([new Uint8Array(bytes)], { type }) })
const saved = { ...engineNet }
const reset = () => { Object.assign(engineNet, saved, { wait: async () => {}, caches: () => undefined, storage: () => undefined }); resetMediaEngine() }
const tick = (ms = 0) => new Promise(r => setTimeout(r, ms))
const fakeStore = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, v), removeItem: k => m.delete(k), m } }
const fakeCaches = () => {
  const store = new Map()
  const c = { put: async (u, r) => { store.set(u, r) }, match: async u => store.get(u), delete: async u => store.delete(typeof u === "string" ? u : u.url),
    keys: async () => [...store.keys()].map(url => ({ url })) }
  return { open: async () => c, has: async () => true, delete: async () => { store.clear(); return true }, store, c }
}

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

test("refused while online is no CORS only when a no-cors HEAD gets through; a drop is retried", async () => {
  reset(); let n = 0
  engineNet.online = () => true
  engineNet.fetch = async (u, init) => { n++; if (init.mode === "no-cors") return { ok: false, status: 0, type: "opaque" }; throw new TypeError("Failed to fetch") }
  await assert.rejects(loadOriginal("https://h/cors.png"), NoCors); assert.equal(n, 2); assert.equal(failedWhy("https://h/cors.png"), "nocors")
  // A drop mid-body from a server that's up (headers came, so CORS passed): down, retried, never probed.
  n = 0
  engineNet.fetch = async (u, init) => { n++; if (init.mode === "no-cors") return { ok: false, status: 0, type: "opaque" }; return { ...res(200), blob: async () => { throw new TypeError("network error") } } }
  await assert.rejects(loadOriginal("https://h/flaky.png"), e => !(e instanceof NoCors)); assert.equal(n, 4) // the server is up: no probe, just retried
  assert.equal(failedWhy("https://h/flaky.png"), "down")
  let online = false
  engineNet.online = () => online
  let first = true; n = 0
  engineNet.wait = async () => { online = true }
  engineNet.fetch = async () => { n++; if (first) { first = false; throw new TypeError("offline") } return res(200) }
  assert.equal((await loadOriginal("https://h/off.png")).size, 10); assert.equal(n, 2)
})

test("408 is retried like a 5xx", async () => {
  reset(); let n = 0
  engineNet.fetch = async () => (++n === 1 ? res(408) : res(200))
  await loadOriginal("https://h/408.png"); assert.equal(n, 2)
})

test("a server that goes quiet frees its slot and is retried as down", async () => {
  reset()
  Object.assign(engineNet, { headersMs: 30, idleMs: 30 })
  const started = []
  const hang = (u, init) => new Promise((ok, no) => init.signal.addEventListener("abort", () => no(Object.assign(new Error("x"), { name: "AbortError" }))))
  engineNet.fetch = (u, init) => { started.push(u); return u.includes("dead") ? hang(u, init) : Promise.resolve(res(200)) }
  const dead = []
  for (let i = 0; i < 6; i++) dead.push(loadOriginal(`https://dead${i}/a.png`, { pri: 0 }).catch(e => e))
  const good = await loadOriginal("https://good/a.png", { pri: 0 })
  assert.equal(good.size, 10)
  for (const e of await Promise.all(dead)) assert.equal(e.why, "down")
  assert.equal(failedWhy("https://dead0/a.png"), "down")
  // A body that stops coming counts too.
  reset(); Object.assign(engineNet, { headersMs: 1000, idleMs: 30 })
  let n = 0
  engineNet.fetch = async (u, init) => {
    n++
    if (n > 1) return res(200)
    return { ...res(200), body: { getReader: () => ({ read: () => new Promise((ok, no) => init.signal.addEventListener("abort", () => no(Object.assign(new Error("x"), { name: "AbortError" })))), cancel: async () => {} }) } }
  }
  assert.equal((await loadOriginal("https://h/stall.png")).size, 10); assert.equal(n, 2)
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

test("disk: the index is saved at once and merged with another tab's", async () => {
  reset(); const st = fakeStore(), cs = fakeCaches()
  engineNet.caches = () => cs; engineNet.storage = () => st
  engineNet.fetch = async () => res(200, 1000)
  st.setItem("nv-media.index", "[]"); await loadOriginal("https://h/a.png"); await tick(5)
  assert.deepEqual(JSON.parse(st.getItem("nv-media.index")).map(e => e[0]), ["https://h/a.png"]) // no 2 s wait
  st.setItem("nv-media.index", JSON.stringify([...JSON.parse(st.getItem("nv-media.index")), ["https://h/b.png", 1000, Date.now()]])) // tab B
  await loadOriginal("https://h/c.png"); await tick(5)
  assert.deepEqual(JSON.parse(st.getItem("nv-media.index")).map(e => e[0]).sort(), ["https://h/a.png", "https://h/b.png", "https://h/c.png"])
})

test("disk: copies the index doesn't know are deleted once a session", async () => {
  reset(); const st = fakeStore(), cs = fakeCaches()
  engineNet.caches = () => cs; engineNet.storage = () => st
  await cs.c.put("https://h/orphan.png", "x"); await cs.c.put("https://h/known.png", "y")
  st.setItem("nv-media.index", JSON.stringify([["https://h/known.png", 1, Date.now()]]))
  await E.tidyDisk()
  assert.deepEqual([...cs.store.keys()], ["https://h/known.png"])
})

test("disk: a copy over the cap is TooBig without a download", async () => {
  reset(); const st = fakeStore(), cs = fakeCaches()
  engineNet.caches = () => cs; engineNet.storage = () => st
  await cs.c.put("https://h/big.png", { blob: async () => new Blob([new Uint8Array(3000)]) })
  st.setItem("nv-media.index", JSON.stringify([["https://h/big.png", 3000, Date.now()]]))
  let n = 0; engineNet.fetch = async () => { n++; return res(200, 3000) }
  await assert.rejects(loadOriginal("https://h/big.png", { maxBytes: 1000 }), e => e instanceof TooBig && e.size === 3000); assert.equal(n, 0)
})

test("sign-out stops downloads, and one that finishes after it is not kept", async () => {
  reset(); const st = fakeStore(), cs = fakeCaches()
  engineNet.caches = () => cs; engineNet.storage = () => st
  let gate; const aborts = []
  engineNet.fetch = (u, init) => new Promise(ok => { init.signal.addEventListener("abort", () => aborts.push(u)); gate = () => ok(res(200, 100)) })
  const p = loadOriginal("https://h/late.png").catch(e => e)
  await tick(); await clearMediaCache()
  assert.deepEqual(aborts, ["https://h/late.png"])
  gate(); assert.equal((await p).name, "AbortError"); await tick(5)
  assert.equal(cs.store.size, 0); assert.equal(st.getItem("nv-media.index"), null)
})

test("a job stopped while queued leaves the queue; the view that comes back gets a fresh one", async () => {
  reset(); const gates = []
  engineNet.fetch = (u, init) => (u.includes("busy") ? new Promise(ok => gates.push(() => ok(res(200)))) : Promise.resolve(res(200)))
  const busy = []
  for (let i = 0; i < 6; i++) busy.push(loadOriginal(`https://busy${i}/a.png`))
  const drop = want("https://h/q.png"); const p1 = loadOriginal("https://h/q.png").catch(e => e.name)
  drop(); assert.equal(await p1, "AbortError") // left the queue after the grace, not when a slot freed
  const w2 = want("https://h/q.png"); const p2 = loadOriginal("https://h/q.png")
  gates.forEach(g => g()); assert.equal((await p2).size, 10); w2(); await Promise.all(busy)
})

test("no cap from the caller still stops at the 25 MB hard cap, by its length or while the body comes", async () => {
  assert.equal(HARD_CAP_BYTES, 25_000_000)
  reset()
  engineNet.fetch = async () => res(200, 30_000_000)
  await assert.rejects(loadOriginal("https://h/huge.png"), e => e instanceof TooBig && e.size === 30_000_000)
  reset()
  // No Content-Length: the read stops once past the cap.
  let read = 0
  const chunk = new Uint8Array(1_000_000)
  engineNet.fetch = async () => ({ ok: true, status: 200, headers: { get: () => null },
    body: { getReader: () => ({ read: async () => { read += chunk.byteLength; return { done: false, value: chunk } }, cancel: async () => {} }) } })
  await assert.rejects(loadOriginal("https://h/endless.png"), TooBig)
  assert.ok(read <= HARD_CAP_BYTES + chunk.byteLength, `stopped near the cap (read ${read})`)
  reset()
  engineNet.fetch = async () => res(200, 1_000)
  assert.equal((await loadOriginal("https://h/small.png")).size, 1_000)
})
