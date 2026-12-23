// A reload in the middle of a split zap forgets nobody who was paid (Tod's fix 4 on PR 4131): the real pill, zap code
// and wallet code, with a pretend wallet and zap service (support/wallet.mjs). No money moves.
import { outcome, paid, walletUri } from "./support/wallet.mjs"
import { draw, settle } from "./support/screen.mjs"
import { registerHooks } from "node:module"
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { setActionContext } from "../src/net/actions.js"
import { putProfile } from "../src/net/profiles.js"
import { connectWallet, ensureWallet, loadWallet } from "../src/net/wallet.js"
import { removeAccount } from "../src/signer/accounts.js"
import { forgetThisBrowser } from "../src/haven/vault.js"

// A reloaded page: the pill and what it remembers are loaded afresh; only localStorage stays.
registerHooks({ resolve(name, context, next) {
  const page = context.parentURL?.split("?page=")[1]
  const r = next(name, context)
  return page && name.endsWith("/song-split-round.js") ? { ...r, url: `${r.url}?page=${page}` } : r
} })
let pages = 0
const reload = async () => (await import(`../src/readers/SongZapSplit.jsx?page=${++pages}`)).SongZapSplit

const sk = generateSecretKey(), me = getPublicKey(sk), STORE = `nv-song-split-rounds:${me}`
const splits = ["ann", "bob", "cat"].map(name => {
  const key = generateSecretKey()
  putProfile(finalizeEvent({ kind: 0, created_at: 1_700_000_000, tags: [], content: JSON.stringify({ name, lud16: `${name}@zaps.example` }) }, key))
  return { pubkey: getPublicKey(key), relay: null, weight: 1 }
})
const none = { query: async () => [], event: async () => ({ ok: true, message: "" }) }
setActionContext({ session: { pubkey: me, method: "nip07" }, signer: { method: "nip07", signEvent: async t => finalizeEvent(t, sk) },
  vault: { outbox: none, feed: none }, account: { follows: [], relays: { read: ["wss://relay.example"], write: ["wss://relay.example"] } } })
ensureWallet(me); await settle(1)
let record = null
await loadWallet(me, { get: async () => record, put: async v => { record = v } })
await connectWallet(walletUri)

let songs = 0, questions = [], answer = false
globalThis.confirm = q => { questions.push(q); return answer }
beforeEach(() => { paid.length = 0; outcome.clear(); questions = []; answer = false; localStorage.clear() })
const until = async (what, why) => { for (let i = 0; i < 100; i++) { if (what()) return; await settle(1) } assert.fail(why) }
const song = () => `36787:${splits[0].pubkey}:song-${++songs}`
async function sheet(Pill, address) {
  const c = await draw(Pill, { splits, address, artist: "The Band" })
  await c.press(/^\s*Zap/)
  const start = () => c.fire(c.root.all(n => n.localName === "button" && n.attributes.class === "primary")[0], "click")
  const zap = async () => { await start(); await until(() => !c.root.all(n => n.localName === "button" && /Zapping/.test(n.textContent)).length, "still zapping") }
  return { ...c, start, zap }
}
/** A page that went away with ann paid, bob's payment under way and cat not reached. */
async function leftMidway(address) {
  outcome.set("bob", "silent")
  const c = await sheet(await reload(), address)
  await c.type(c.first("input"), "30")
  await c.start()
  await until(() => paid.length === 2, "bob's payment never went to the wallet")
  assert.deepEqual(JSON.parse(localStorage.getItem(STORE))[address].map(p => p.state), ["paid", "paying", "unpaid"], "written down while the wallet is still paying")
  c.unmount(); outcome.clear()
}

test("reloaded mid-payment: the paid one stays paid, the one under way is asked about, the unpaid one is paid", async () => {
  const address = song()
  await leftMidway(address)
  const d = await sheet(await reload(), address)
  assert.match(d.text(), /Sent 1 of 3\. Didn't go through: cat\. May have been paid: bob\./)
  await d.zap()
  assert.deepEqual(paid, [["ann", 10], ["bob", 10], ["cat", 10]], "a no: bob isn't paid again")
  assert.match(questions[0], /^bob may already have been paid 10 sats/); assert.equal(questions.length, 1)
  d.unmount()
  // Another reload, and a yes.
  answer = true
  const e = await sheet(await reload(), address)
  assert.match(e.text(), /Zap the 1 left, 10 sats/)
  await e.zap()
  assert.deepEqual(paid.slice(3), [["bob", 10]])
  assert.match(e.text(), /Sent to all 3/)
  assert.equal(localStorage.getItem(STORE), null, "everyone is paid: nothing is kept")
  e.unmount()
})

test("a confirmed new zap forgets the old one for good; another song's stays", async () => {
  const address = song(), other = song()
  await leftMidway(address); paid.length = 0; await leftMidway(other)
  const d = await sheet(await reload(), address)
  await d.press("Start a new zap for everyone")
  assert.ok(address in JSON.parse(localStorage.getItem(STORE)), "a no keeps it")
  answer = true
  await d.press("Start a new zap for everyone")
  assert.deepEqual(Object.keys(JSON.parse(localStorage.getItem(STORE))), [other])
  d.unmount()
  const e = await sheet(await reload(), address)
  assert.doesNotMatch(e.text(), /left/)
  e.unmount()
})

test("when it can't be saved it says so and asks before anyone is paid", async () => {
  const real = localStorage.setItem
  localStorage.setItem = () => { throw new Error("full") }
  try {
    const c = await sheet(await reload(), song())
    await c.type(c.first("input"), "30")
    await c.zap()
    assert.deepEqual(paid, [], "a no: nobody is paid")
    assert.equal(questions.length, 1); assert.match(questions[0], /can't save who has been paid/)
    assert.match(c.text(), /Zap 30 sats/, "as it was before")
    answer = true
    await c.zap()
    assert.equal(paid.length, 3); assert.equal(questions.length, 2, "asked once a try")
    c.unmount()
  } finally { localStorage.setItem = real }
})

test("sign-out and Remove account delete it, and a payment still under way doesn't write it back", async () => {
  const idb = { databases: async () => [], deleteDatabase: () => { const r = {}; setTimeout(() => r.onsuccess?.()); return r } }
  const session = { getItem: () => null, setItem() {}, removeItem() {} }
  const ways = {
    "sign-out": () => forgetThisBrowser({ vault: { haven: { stop: async () => {} } }, pubkey: me, idb, session, sw: undefined }),
    "remove account": () => removeAccount({ account: { pubkey: me, method: "nip07" }, idb, session }),
  }
  for (const [name, forget] of Object.entries(ways)) {
    paid.length = 0
    await leftMidway(song())
    await forget()
    assert.equal(localStorage.getItem(STORE), null, name)
  }
  // Signed out between two payments: the rest aren't paid, and nothing is written.
  paid.length = 0
  const c = await sheet(await reload(), song())
  await c.type(c.first("input"), "30")
  const real = globalThis.fetch
  globalThis.fetch = async u => { if (String(u).includes("/cb/bob")) await ways["sign-out"](); return real(u) }
  try { await c.zap() } finally { globalThis.fetch = real }
  assert.deepEqual(paid.map(p => p[0]), ["ann", "bob"])
  assert.equal(localStorage.getItem(STORE), null)
  c.unmount()
})
