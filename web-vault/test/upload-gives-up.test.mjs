// An upload that gets no answer, from a server or from the signer, ends, so the next server or photo has its turn.
import "./support/no-network.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as upload from "../src/net/upload.js"
const { sha256Hex, uploadPhoto, uploadLimits = {} } = upload
Object.assign(uploadLimits, { signer: 150, precheck: 100, stall: 150, put: 150 })

const sk = generateSecretKey(), me = getPublicKey(sk), never = new Promise(() => {})
const ctx = (signEvent = async t => finalizeEvent(t, sk)) => ({ session: { pubkey: me }, signer: { method: "nip07", signEvent } })
const photo = () => new File([new Uint8Array([1, 2, 3, 4])], "a.gif", { type: "image/gif" })
const takes = async (url, body) => { const sha256 = await sha256Hex(new Uint8Array(body)); return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ url: `${new URL(url).origin}/${sha256}.gif`, sha256 }) } }
const servers = ["https://quiet.example", "https://good.example"]
const soon = p => Promise.race([p, new Promise((_, no) => setTimeout(() => no(new Error("still waiting")), 1500))])

for (const part of ["HEAD", "PUT"]) test(`a server that never answers the ${part} is passed over, asked once`, async () => {
  const asked = []
  const up = await soon(uploadPhoto(photo(), { ctx: ctx(), servers, raw: true, wait: async () => {}, fetch: async (url, o) => {
    if (url.includes("quiet") && o.method === part) { asked.push(url); return never }
    return o.method === "HEAD" ? { ok: true, status: 200, headers: { get: () => null } } : takes(url, o.body)
  } }))
  assert.equal(up.server, "https://good.example"); assert.equal(asked.length, 1)
})

test("every server quiet: it says which and why", async () => {
  await assert.rejects(soon(uploadPhoto(photo(), { ctx: ctx(), servers, raw: true, fetch: async () => never })), /quiet\.example: didn't answer in time · good\.example: didn't answer in time/)
})

test("a slow upload whose bytes are still going up isn't given up on", async () => {
  const real = globalThis.XMLHttpRequest, realFetch = globalThis.fetch, seen = []
  globalThis.fetch = async () => ({ ok: true, status: 200, headers: { get: () => null } })
  globalThis.XMLHttpRequest = class {
    upload = {}; status = 200; open(_, url) { this.url = url } setRequestHeader() {} getResponseHeader() { return null } abort() { clearInterval(this.t); this.onabort() }
    send(body) { let n = 0; this.t = setInterval(async () => { if (++n <= 5) return this.upload.onprogress({ lengthComputable: true, loaded: n, total: 5 }); clearInterval(this.t); this.responseText = JSON.stringify(await (await takes(this.url, body)).json()); this.onload() }, 70) }
  }
  try {
    const up = await uploadPhoto(photo(), { ctx: ctx(), servers: ["https://good.example"], raw: true, onProgress: p => seen.push(p) })
    assert.equal(up.server, "https://good.example"); assert.equal(seen.at(-1), 1)
  } finally { globalThis.XMLHttpRequest = real; globalThis.fetch = realFetch }
})

test("a signer that never answers ends the upload; Stop ends it at once", async () => {
  await assert.rejects(soon(uploadPhoto(photo(), { ctx: ctx(() => never), servers, raw: true, fetch: async () => never })), /signer didn't answer/)
  uploadLimits.signer = 60_000
  const stop = new AbortController(); setTimeout(() => stop.abort(), 30)
  await assert.rejects(soon(uploadPhoto(photo(), { ctx: ctx(() => never), servers, raw: true, signal: stop.signal, fetch: async () => never })), { name: "AbortError" })
  uploadLimits.signer = 150
})

test("a composer keeps its media servers only when the list was found", async () => {
  const quiet = { query: async () => [], event: async () => ({}) }, c = { session: { pubkey: me }, vault: { outbox: quiet }, account: { relays: { read: [], write: [] } } }
  const mine = finalizeEvent({ kind: 10063, created_at: 1_700_000_000, content: "", tags: [["server", "https://mine.example"]] }, sk)
  assert.equal(await upload.knownMediaServers(c, { query: async () => [] }), null)
  assert.deepEqual(await upload.knownMediaServers(c, { query: async () => [mine] }), ["https://mine.example"])
  // Until then a photo goes to the usual ones.
  const up = await uploadPhoto(photo(), { ctx: ctx(), servers: null, raw: true, fetch: async (url, o) => (o.method === "HEAD" ? { ok: true, status: 200 } : takes(url, o.body)) })
  assert.equal(up.server, upload.DEFAULT_MEDIA_SERVERS[0])
})
