// Zapping a song's payees again after some of it failed (web bug hunt 2026-12-22, #8): the real pill, zap code and
// wallet code, with a pretend wallet and zap service (support/wallet.mjs). No money moves.
import { otherWalletUri, outcome, paid, paidBy, walletPubkey, walletUri } from "./support/wallet.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { Relay } from "nostr-tools/relay"
import { actionContext, setActionContext } from "../src/net/actions.js"
import { putProfile } from "../src/net/profiles.js"
import { endPending, pendingKey } from "../src/net/zap-receipt-watch.js"
import { connectWallet, disconnectWallet, ensureWallet, loadWallet, payInvoice, setDefaultZap } from "../src/net/wallet.js"
import { zap } from "../src/net/zaps.js"
const { SongZapSplit } = await import("../src/readers/SongZapSplit.jsx")
const { roundOf } = await import("../src/readers/song-split-round.js")
const { zapMayStillPay } = await import("../src/components/ZapButton.jsx")

const sk = generateSecretKey(), me = getPublicKey(sk)
const payee = name => {
  const key = generateSecretKey()
  putProfile(finalizeEvent({ kind: 0, created_at: 1_700_000_000, tags: [], content: JSON.stringify({ name, lud16: `${name}@zaps.example` }) }, key))
  return { pubkey: getPublicKey(key), relay: null, weight: 1 }
}
const splits = ["ann", "bob", "cat"].map(payee)
const none = { query: async () => [], event: async () => ({ ok: true, message: "" }) }
setActionContext({ session: { pubkey: me, method: "nip07" }, signer: { method: "nip07", signEvent: async t => finalizeEvent(t, sk) },
  vault: { outbox: none, feed: none }, account: { follows: [], relays: { read: ["wss://relay.example"], write: ["wss://relay.example"] } } })
ensureWallet(me); await settle(1)
let record = null
await loadWallet(me, { get: async () => record, put: async v => { record = v } })
await connectWallet(walletUri)

let songs = 0, questions = [], answer = false
globalThis.confirm = q => { questions.push(q); return answer }
beforeEach(() => { paid.length = 0; outcome.clear(); questions = []; answer = false })
const song = () => `36787:${splits[0].pubkey}:song-${++songs}`
const until = async (what, why) => { for (let i = 0; i < 100; i++) { if (what()) return; await settle(1) } assert.fail(why) }
/** The sheet open on `address`, `sats` typed in. */
async function sheet(address, sats) {
  const c = await draw(SongZapSplit, { splits, address, artist: "The Band" })
  await c.press(/^\s*Zap/)
  if (sats) await c.type(c.first("input"), String(sats))
  const zap = async () => { await c.fire(c.root.all(n => n.localName === "button" && n.attributes.class === "primary")[0], "click"); await until(() => c.root.all(n => n.localName === "button" && /Zapping/.test(n.textContent)).length === 0, "still zapping") }
  return { ...c, zap }
}

test("Zap again after one failed pays only that one, the same amount", async () => {
  outcome.set("bob", "fails")
  const c = await sheet(song(), 30)
  await c.zap()
  assert.deepEqual(paid, [["ann", 10], ["bob", 10], ["cat", 10]])
  assert.match(c.text(), /Sent 2 of 3\. Didn't go through: bob\./)
  assert.match(c.text(), /Zap the 1 left, 10 sats/)
  outcome.delete("bob")
  await c.zap()
  assert.deepEqual(paid.slice(3), [["bob", 10]])
  assert.match(c.text(), /Sent to all 3/)
  assert.deepEqual(questions, [], "a clear failure asks nothing")
  // All paid: the next Zap is a new one, for everyone.
  await c.zap()
  assert.equal(paid.length, 7)
  c.unmount()
})

test("who was paid is remembered when the sheet is closed, or the pill drawn again", async () => {
  outcome.set("cat", "fails")
  const address = song()
  const c = await sheet(address, 30)
  await c.zap()
  c.unmount()
  outcome.delete("cat")
  const d = await sheet(address)
  assert.match(d.text(), /Zap the 1 left, 10 sats/)
  await d.zap()
  assert.deepEqual(paid.slice(3), [["cat", 10]])
  d.unmount()
  // Another song starts from nothing.
  const e = await sheet(song(), 30)
  await e.zap()
  assert.equal(paid.length, 7)
  e.unmount()
})

test("a payment whose result is unclear is paid again only after a yes, asked each time", async () => {
  outcome.set("bob", "unclear"); outcome.set("cat", "fails")
  const c = await sheet(song(), 30)
  await c.zap()
  assert.match(c.text(), /Sent 1 of 3\. Didn't go through: cat\. May have been paid: bob\. Check your wallet\./)
  outcome.delete("cat")
  await c.zap()
  assert.deepEqual(paid.slice(3), [["cat", 10]], "no: only the one that failed is paid")
  assert.equal(questions.length, 1)
  assert.match(questions[0], /^bob may already have been paid 10 sats/)
  answer = true; outcome.set("bob", "fails")
  await c.zap()
  assert.deepEqual(paid.slice(4), [["bob", 10]])
  assert.equal(questions.length, 2, "one question a try")
  assert.match(c.text(), /May have been paid: bob/, "the first payment may still have gone through")
  outcome.delete("bob")
  await c.zap()
  assert.equal(questions.length, 3)
  assert.match(c.text(), /Sent to all 3/)
  c.unmount()
})

test("a new zap for everyone names who may have been paid and asks first; a no keeps the round (Tron, PR 4131)", async () => {
  // Ten minutes on, the older "may still pay" question no longer asks.
  const later = () => { for (const s of splits) endPending(pendingKey({ recipient: s.pubkey })) }
  later()
  outcome.set("bob", "unclear")
  const c = await sheet(song(), 30)
  await c.zap()
  outcome.delete("bob")
  later()
  await c.press("Start a new zap for everyone")
  assert.equal(questions.length, 1)
  assert.match(questions[0], /^bob may already have been paid\. Check your wallet first\./)
  assert.match(c.text(), /May have been paid: bob/)
  await c.zap()
  assert.equal(paid.length, 3, "a no to both: nobody is paid again")
  answer = true
  await c.press("Start a new zap for everyone")
  await c.zap()
  assert.deepEqual(paid.slice(3), [["ann", 10], ["bob", 10], ["cat", 10]])
  assert.equal(questions.length, 3)
  c.unmount()
})

test("a new zap for everyone asks nothing when it's clear who wasn't paid", async () => {
  outcome.set("cat", "fails")
  const c = await sheet(song(), 30)
  await c.zap()
  await c.press("Start a new zap for everyone")
  assert.deepEqual(questions, [])
  assert.match(c.text(), /Zap 30 sats/)
  c.unmount()
})

test("a wallet error that doesn't rule the payment out is unclear too, not a failure", async () => {
  outcome.set("bob", "odd")
  const c = await sheet(song(), 30)
  await c.zap()
  assert.match(c.text(), /May have been paid: bob/); assert.doesNotMatch(c.text(), /Didn't go through/)
  await c.zap()
  assert.equal(paid.length, 3, "a no: bob isn't paid again"); assert.match(questions[0], /^bob may already have been paid 10 sats/)
  c.unmount()
})

test("a wallet disconnected or swapped midway pays no one else; a new tap pays the rest from the wallet linked then (Web 6; Tron, PR 4415)", async () => {
  for (const change of [() => connectWallet(otherWalletUri), () => disconnectWallet()]) {
    await connectWallet(walletUri)
    for (const s of splits) endPending(pendingKey({ recipient: s.pubkey })) // the tests before left some waiting
    paid.length = 0; paidBy.length = 0
    outcome.set("ann", "slow")
    const address = song(), key = `${me}|${address}`
    const c = await sheet(address, 30)
    c.zap().catch(() => {}) // with no wallet the sheet goes away: the round says when it's over
    await until(() => paid.length === 1, "the first one wasn't asked for")
    await change()
    await until(() => roundOf(key)?.busy === false, "still zapping")
    assert.deepEqual(paid, [["ann", 10]], "nobody after the first")
    assert.deepEqual(roundOf(key).parts.map(p => p.state), ["paid", "unpaid", "unpaid"])
    c.unmount()
    outcome.clear()
    await connectWallet(otherWalletUri)
    const d = await sheet(address)
    assert.match(d.text(), /Zap the 2 left, 20 sats/)
    await d.zap()
    assert.deepEqual(paid.slice(1), [["bob", 10], ["cat", 10]])
    assert.equal(paidBy[0], walletPubkey); assert.equal(new Set(paidBy.slice(1)).size, 1); assert.notEqual(paidBy[1], walletPubkey)
    d.unmount()
  }
  await connectWallet(walletUri)
})

test("a new default amount midway changes nothing: everyone is paid", async () => {
  for (const s of splits) endPending(pendingKey({ recipient: s.pubkey }))
  outcome.set("ann", "slow")
  const c = await sheet(song(), 30), zapping = c.zap()
  await until(() => paid.length === 1, "the first one wasn't asked for")
  await setDefaultZap(50)
  await zapping
  assert.deepEqual(paid, [["ann", 10], ["bob", 10], ["cat", 10]])
  c.unmount()
})

test("one zap: a wallet that goes away before the request is out pays nothing", async () => {
  const ctx = actionContext(), once = f => { let p; return () => p ??= f() }
  const at = {
    "while the invoice is fetched": gone => ({ fetchImpl: async href => { const r = await fetch(href); if (String(href).includes("/cb/")) await gone(); return r } }),
    "while its relay connects": gone => ({ pay: (conn, pr, o) => payInvoice(conn, pr, { ...o, connect: async url => { const r = await Relay.connect(url); await gone(); return r } }) }),
  }
  for (const [when, deps] of Object.entries(at)) for (const change of [() => disconnectWallet(), () => connectWallet(otherWalletUri), () => disconnectWallet().then(() => connectWallet(walletUri))]) {
    await connectWallet(walletUri); paid.length = 0
    const err = await zap(ctx, { recipient: splits[0].pubkey, sats: 5 }, deps(once(change))).then(() => null, e => e)
    assert.match(err?.message ?? "it was paid", /disconnected or switched, so nothing was sent/, when)
    assert.equal(zapMayStillPay(err), false); assert.deepEqual(paid, [], when)
  }
  await connectWallet(walletUri)
  await zap(ctx, { recipient: splits[0].pubkey, sats: 5 })
  assert.deepEqual(paid, [["ann", 5]], "left alone, it pays")
})
