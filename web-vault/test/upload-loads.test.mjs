// After a media server's 200 the file is asked for: a server that says yes and has no file is a failed one.
// Real servers on 127.0.0.1 behind public-looking names (a home-network link isn't checked); throwaway keys.
import test from "node:test"
import assert from "node:assert/strict"
import http from "node:http"
import { createHash } from "node:crypto"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { uploadPhoto } from "../src/net/upload.js"
import { loadLimits, pastCache } from "../src/net/upload-loads.js"
import { sendGroupMedia } from "../src/net/group-photo.js"

const sk = generateSecretKey()
const ctx = { session: { pubkey: getPublicKey(sk) }, signer: { signEvent: async t => finalizeEvent(t, sk) } }
const photo = () => new File([new Uint8Array([1, 2, 3, 4])], "a.gif", { type: "image/gif" })

/** A media server that takes every upload; `answer(n, req, res)` is what its nth download gets. */
const ports = new Map() // host -> its local port
const local = (url, o) => { const u = new URL(url); return fetch(`http://127.0.0.1:${ports.get(u.hostname)}${u.pathname}${u.search}`, o) }
async function stub(t, answer, host = `media${ports.size}.example`) {
  const gets = [], puts = []
  const srv = http.createServer((req, res) => {
    if (req.method === "HEAD") return res.end()
    if (req.method === "PUT") {
      const h = createHash("sha256")
      return req.on("data", d => h.update(d)).on("end", () => {
        const sha256 = h.digest("hex")
        puts.push(sha256)
        res.setHeader("Content-Type", "application/json")
        res.end(JSON.stringify({ url: `${base}/${sha256}.gif`, sha256 }))
      })
    }
    gets.push({ url: req.url, auth: req.headers.authorization })
    answer(gets.length, req, res)
  })
  await new Promise(r => srv.listen(0, "127.0.0.1", r))
  ports.set(host, srv.address().port)
  const base = `https://${host}`
  t.after(() => { srv.closeAllConnections(); srv.close() })
  return { base, gets, puts }
}
const says = status => (_, req, res) => { res.statusCode = status; res.end("x") }
const run = (servers, o = {}) => {
  const waits = []
  return { waits, up: uploadPhoto(photo(), { ctx, servers: servers.map(s => s.base), raw: true, fetch: local, wait: async ms => { waits.push(ms) }, ...o }) }
}

test("it loads: done after one ask, no wait, nothing signed", async t => {
  const a = await stub(t, says(200))
  const { up, waits } = run([a])
  const r = await up
  assert.equal(r.server, a.base)
  assert.doesNotMatch(r.url, /nvcheck/, "the note gets the plain link")
  assert.equal(a.gets.length, 1)
  assert.equal(a.gets[0].auth, undefined)
  assert.deepEqual(waits, [])
})

for (const status of [404, 410]) test(`always ${status}: the next server is used, after about 5 s of asking`, async t => {
  const lost = await stub(t, says(status)), good = await stub(t, says(200))
  const { up, waits } = run([lost, good])
  assert.equal((await up).server, good.base)
  assert.equal(lost.puts.length, 1, "not sent to it twice")
  assert.equal(waits.reduce((a, b) => a + b, 0), 5000)
  const asked = lost.gets.map(g => g.url)
  assert.equal(new Set(asked).size, asked.length, "no ask can be answered from a kept 404")
  assert.doesNotMatch(asked.at(-1), /\?/, "the link as the note would have it is asked for last")
})

test("every server loses it: the upload fails naming each, and a message with it isn't sent", async t => {
  const a = await stub(t, says(404)), b = await stub(t, says(404))
  await assert.rejects(run([a, b]).up, e => [a, b].every(s => e.message.includes(`${new URL(s.base).host}: said it took the file, but the link doesn't load`)))
  let sent = 0
  await assert.rejects(sendGroupMedia(ctx, { relay: "wss://r.example", id: "g" }, "hi", [{ file: photo() }], {
    servers: [a.base], refuse: () => null, send: () => { sent++ }, size: async () => null,
    upload: (f, o) => uploadPhoto(f, { ...o, raw: true, fetch: local, wait: async () => {} }),
  }), /Nothing was sent.*link doesn't load/)
  assert.equal(sent, 0)
})

test("404 at first, then it loads: done, on that server", async t => {
  const a = await stub(t, (n, req, res) => says(n < 3 ? 404 : 200)(n, req, res)), b = await stub(t, says(200))
  const { up, waits } = run([a, b])
  assert.equal((await up).server, a.base)
  assert.deepEqual(waits, [1000, 1500])
  assert.equal(b.puts.length, 0)
})

test("a server that turns down any query but has the file is kept", async t => {
  const a = await stub(t, (n, req, res) => says(req.url.includes("?") ? 404 : 200)(n, req, res))
  assert.equal((await run([a]).up).server, a.base)
})

for (const status of [401, 403, 429, 500, 503]) test(`${status} is no telling: the upload stands`, async t => {
  const a = await stub(t, says(status))
  assert.equal((await run([a]).up).server, a.base)
  assert.equal(a.gets.length, 1)
})

test("no answer, or a dropped connection: the upload stands", async t => {
  const was = loadLimits.ask
  loadLimits.ask = 100
  t.after(() => { loadLimits.ask = was })
  const quiet = await stub(t, () => {}), drops = await stub(t, (n, req) => req.socket.destroy())
  assert.equal((await run([quiet]).up).server, quiet.base)
  assert.equal((await run([drops]).up).server, drops.base)
})

test("Stop while asking ends the upload; no other server is tried", async t => {
  const stop = new AbortController()
  const a = await stub(t, says(404)), b = await stub(t, says(200))
  await assert.rejects(run([a, b], { signal: stop.signal, wait: async () => stop.abort() }).up, { name: "AbortError" })
  assert.equal(b.puts.length, 0)
})

test("a home-network or .fips link isn't asked for", async t => {
  for (const host of ["10.0.0.5", "box.local", "npub1abc.fips"]) {
    const a = await stub(t, says(404), host)
    assert.equal((await run([a]).up).server, a.base)
    assert.equal(a.gets.length, 0, host)
  }
})

test("a link that has a query keeps it", () => {
  assert.equal(pastCache("https://a.example/x.jpg?t=a%20b", "m"), "https://a.example/x.jpg?t=a%20b&nvcheck=m")
  assert.equal(pastCache("https://a.example/x.jpg", "m"), "https://a.example/x.jpg?nvcheck=m")
})
