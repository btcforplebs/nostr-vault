// What the composer tests share: drafts kept in memory, a page that knows how deep it is, a signer that can be made to
// wait, relays that answer in here, and media servers that take an upload when told to. Throwaway keys only.
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { createHash } from "node:crypto"
import "./no-network.mjs"
import "./screen.mjs"
import { pool } from "../../src/net/pool.js"

const dbs = new Map()
globalThis.indexedDB = {
  open: name => {
    const req = {}
    setTimeout(() => {
      const data = dbs.get(name) ?? new Map(); dbs.set(name, data)
      req.result = { close() {}, transaction: () => {
        const tx = { objectStore: () => ({ get: k => ({ result: data.get(k) }), put: (v, k) => { data.set(k, v); return {} }, delete: k => { data.delete(k); return {} } }) }
        setTimeout(() => tx.oncomplete?.())
        return tx
      } }
      req.onsuccess?.()
    })
    return req
  },
}
URL.createObjectURL = () => "blob:local"
URL.revokeObjectURL = () => {}

/** The page's history: `backs` counts history.back(), `depth` is how many of the app's pages are behind it. */
export const nav = { backs: 0, start(depth = 2) { this.backs = 0; globalThis.location = { hash: "#/compose", hostname: "nostrvault.app" }; globalThis.history = { state: { nvDepth: depth }, back: () => { this.backs++ }, replaceState() {} } } }

/** A signed-in account. `gate`: what the signer waits for; `relay(url)`: a relay's answer (throws: refused). */
export function account({ gate = null, relay = () => "ok", draft } = {}) {
  const sk = generateSecretKey(), pubkey = getPublicKey(sk), asked = [], stored = [], published = []
  const db = `haven:${pubkey}:drafts`
  dbs.set(db, new Map(draft ? Object.entries(draft) : []))
  pool.publish = (urls, e) => { published.push(e); return urls.map(async u => relay(u)) }
  pool.querySync = async () => []
  const uploads = t => t.kind === 24242 // an upload's own permission is never held back
  const ctx = {
    session: { pubkey }, account: { relays: { write: ["wss://relay.example"], read: [] }, follows: [] },
    signer: { method: "nip07", signEvent: async t => { asked.push(t); if (!uploads(t)) await gate; return finalizeEvent(t, sk) } },
    vault: { outbox: { event: async e => { stored.push(e); return { ok: true } }, query: async () => [] }, feed: { query: async () => [] } },
  }
  return { ctx, pubkey, stored, published, drafts: () => dbs.get(db), asked: () => asked.filter(t => !uploads(t)) }
}

/** Media servers for one test: `take(ok)` lets the uploads waiting (and later ones) end. -> { take, stopped } */
export function mediaServer(t) {
  const saved = { x: globalThis.XMLHttpRequest, f: globalThis.fetch }
  t.after(() => { globalThis.XMLHttpRequest = saved.x; globalThis.fetch = saved.f })
  let take
  const go = new Promise(r => { take = r }), seen = { stopped: 0, puts: 0, take: ok => take(ok) }
  const answer = async body => {
    seen.puts++
    if (!await go) return { ok: false, status: 400, headers: { get: () => "not today" }, json: async () => ({}) }
    const hash = createHash("sha256").update(body).digest("hex")
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ sha256: hash, url: `https://media.example/${hash}`, type: "image/png" }) }
  }
  globalThis.XMLHttpRequest = undefined // so every upload goes through fetch
  globalThis.fetch = (url, { method, body, signal } = {}) => {
    if (method === "HEAD") return Promise.resolve({ ok: true, status: 200, headers: { get: () => null } })
    return new Promise((ok, no) => {
      signal?.addEventListener("abort", () => { seen.stopped++; no(Object.assign(new Error("Stopped"), { name: "AbortError" })) })
      answer(body).then(ok, no)
    })
  }
  return seen
}

export const picture = (name = "a.png", type = "image/png") => new File([new Uint8Array([1, 2, 3, name.length])], name, { type })
