// What Messages does with the messages an extra relay had (net/dms.js foundExtra). Throwaway keys, no network.
import "./support/no-network.mjs"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { whoToKeep } from "../src/net/dm-extra-relays.js"
import { foundExtra, getMessages, loadMessages, resetMessages, watchMessages } from "../src/net/dms.js"
import { inboxReadTo, noteInboxReadTo } from "../src/net/dm-extra-state.js"
import { pool } from "../src/net/pool.js"
after(() => pool.destroy())

const sk = generateSecretKey(), me = getPublicKey(generateSecretKey()), now = () => Math.floor(Date.now() / 1000)
const old = (content, back) => finalizeEvent({ kind: 4, created_at: now() - back, tags: [["p", me]], content }, sk)
const rig = method => {
  const asked = [], crypto = { decrypt04: async (_, c) => { asked.push(c); return c }, decrypt: async () => { throw new Error("no") } }
  const ctx = { session: { pubkey: me, method }, signer: {}, vault: { chat: { query: async () => [], event: async () => ({ ok: true }) } } }
  return { ctx, asked, crypto, load: () => loadMessages(ctx, [], { crypto, cache: false }), find: evs => foundExtra(ctx, evs, { crypto }) }
}
const words = () => [...getMessages().messages.values()].map(m => m.content).sort()

test("before Messages has loaded nothing is opened; after it, both new and old show", async () => {
  resetMessages(me)
  const r = rig("nip07")
  await r.find([old("early", 60)]); assert.deepEqual(r.asked, [])
  await r.load(); await r.find([old("new", 60), old("long ago", 40 * 86400)])
  assert.deepEqual(words(), ["long ago", "new"])
})

test("a bunker is asked only while someone listens, and never for the old ones", async () => {
  resetMessages(me)
  const r = rig("nip46")
  await r.load(); await r.find([old("quiet", 60)])
  assert.deepEqual(r.asked, []); assert.equal(getMessages().more, 1)
  const stop = watchMessages(r.ctx, ["wss://r.example"], { crypto: r.crypto, subscribe: () => ({ close() {} }) })
  await r.find([old("heard", 60), old("long ago", 40 * 86400)]); await new Promise(x => setTimeout(x, 20))
  assert.deepEqual(r.asked.filter(c => c !== "still there?"), ["heard"]); assert.equal(getMessages().more, 2)
  stop()
})

test("a message from an extra relay doesn't make the inbox look read up to it", async () => {
  const store = new Map(), week = now() - 7 * 86400
  globalThis.localStorage = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, String(v)), removeItem: k => store.delete(k) }
  store.set("nv-session", JSON.stringify({ method: "nip07", pubkey: me }))
  noteInboxReadTo(me, week); noteInboxReadTo(me, now()) // the first note stands
  resetMessages(me)
  const r = rig("nip07"), floors = []
  r.ctx.vault.chat.query = async () => [old("from an extra relay", 3600)]
  // A relay that is only ever read a page at a time: how far back does the read go?
  const query = async (_, f) => { if (f.kinds[0] !== 1059) return []; const until = f.until ?? now(); floors.push(until); return Array.from({ length: 500 }, (_, i) => ({ id: `${until}-${i}`.padStart(64, "0"), kind: 7, created_at: until - i * 300, tags: [] })) }
  await loadMessages(r.ctx, ["wss://in.example"], { crypto: r.crypto, cache: false, query })
  assert.ok(Math.min(...floors) < week + 2 * 86400)
  assert.equal(inboxReadTo(me), null) // read whole: forgotten
  delete globalThis.localStorage
})

test("while a load still opens messages, nobody is taken for a stranger for sure", async () => {
  resetMessages(me)
  const r = rig("nip07"), sure = () => whoToKeep(me, { trusted: new Set(), blocked: new Set() }).sure
  await r.load(); assert.equal(sure(), true)
  // Loaded before, so `loaded` stays true, and `more` is 0 until this load knows what it leaves.
  let go; const slow = loadMessages({ ...r.ctx, vault: { chat: { query: () => new Promise(ok => { go = () => ok([]) }), event: async () => ({ ok: true }) } } }, [], { crypto: r.crypto, cache: false })
  await new Promise(ok => setTimeout(ok, 5))
  assert.equal(getMessages().loaded, true); assert.equal(getMessages().more, 0); assert.equal(sure(), false)
  go(); await slow; assert.equal(sure(), true)
  await loadMessages(null, []).catch(() => {}); assert.equal(sure(), true, "one that failed isn't running any more")
})
