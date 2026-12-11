// W1: the payer seam. A zap pays from the wallet walletState().payer names (the iPhone's WalletRules.payer +
// ZapPayer), the built-in wallet melts as CashuWalletService.payInvoice does, and a chosen built-in wallet never falls
// back to the NWC link. Fakes only, no mint, no real sats.
import test from "node:test"
import assert from "node:assert/strict"
import { payerOf, canPay, payerNow } from "../src/net/wallet.js"
import { payFromCashu, payOrder, payZap, triesNextMint } from "../src/net/cashu/payer.js"
import { CashuError } from "../src/net/cashu/engine.js"

test("which wallet pays: none, the only one, else the choice, NWC until one is made", () => {
  assert.equal(payerOf({ nwc: false, cashu: false }), null)
  assert.equal(payerOf({ nwc: true, cashu: false, stored: "cashu" }), "cashu")
  assert.equal(payerOf({ nwc: false, cashu: false, stored: "cashu" }), "cashu")
  assert.equal(payerOf({ nwc: true, cashu: false, stored: "nwc" }), "nwc")
  assert.equal(payerOf({ nwc: false, cashu: true, stored: "nwc" }), "cashu")
  assert.equal(payerOf({ nwc: true, cashu: true }), "nwc")
  assert.equal(payerOf({ nwc: true, cashu: true, stored: "cashu" }), "cashu")
  assert.equal(canPay({ status: "none", payer: null }), false)
  assert.equal(canPay({ status: "none", payer: "cashu" }), true)
  assert.equal(payerNow({ status: "ready", conn: {} }), "nwc", "a state from before W1 is the NWC link")
})

test("mints pay biggest first, ties by URL; only refusals before the spend try the next", () => {
  assert.deepEqual(payOrder({ per_mint: { "https://b": 50, "https://a": 50, "https://c": 0, "https://d": 80 } }).map(m => m.mint), ["https://d", "https://a", "https://b"])
  assert.deepEqual(["not_enough", "no_change", "unknown_mint", "pending", "busy", "error"].map(triesNextMint), [true, true, true, false, false, false])
})

function engine({ perMint = { "https://a": 100 }, pending = [], recovers = true, quote = (m) => ({ id: "q-" + m, mint: m, amount: 21, fee_reserve: 2 }), melt = q => ({ preimage: "ab".repeat(32), spent: 23, change: 0 }) } = {}) {
  const calls = []
  return { calls, async call(method, args) {
    calls.push([method, args])
    if (method === "pending") return pending
    if (method === "recover") { if (recovers) pending = pending.filter(p => p.stuck); return null }
    if (method === "balance") return { total: Object.values(perMint).reduce((a, b) => a + b, 0), per_mint: perMint }
    if (method === "quote_melt") { const q = quote(args.mint); if (q instanceof Error) throw q; return q }
    if (method === "melt") { const r = melt(args.melt); if (r instanceof Error) throw r; return r }
    throw new Error(method)
  } }
}

test("the built-in wallet melts at one mint and hands back the preimage", async () => {
  const e = engine()
  const r = await payFromCashu(e, "lnbc210n1fake")
  assert.equal(r.preimage, "ab".repeat(32))
  assert.deepEqual(e.calls.map(c => c[0]), ["pending", "balance", "quote_melt", "melt"])
})

test("not enough at the biggest mint (fee included) moves on; none enough is not_enough", async () => {
  const e = engine({ perMint: { "https://a": 22, "https://b": 30 } })
  await payFromCashu(e, "lnbc")
  assert.equal(e.calls.find(c => c[0] === "melt")[1].melt.mint, "https://b")
  await assert.rejects(payFromCashu(engine({ perMint: { "https://a": 22 } }), "lnbc"), { code: "not_enough" })
  await assert.rejects(payFromCashu(engine({ perMint: {} }), "lnbc"), { code: "not_enough" })
})

test("pending stops at once: never a second mint for the same invoice", async () => {
  const e = engine({ perMint: { "https://a": 100, "https://b": 90 }, melt: () => new CashuError("pending", "pending") })
  await assert.rejects(payFromCashu(e, "lnbc"), { code: "pending" })
  assert.equal(e.calls.filter(c => c[0] === "melt").length, 1)
})

test("an earlier unsettled payment blocks a new one; a stuck one doesn't", async () => {
  await assert.rejects(payFromCashu(engine({ pending: [{ id: 1, mint: "https://a" }], recovers: false }), "lnbc"), { code: "busy" })
  assert.ok((await payFromCashu(engine({ pending: [{ id: 1, mint: "https://a" }] }), "lnbc")).preimage, "recover cleared it")
  const e = engine({ pending: [{ id: 1, mint: "https://a", stuck: "no restore" }] })
  assert.ok((await payFromCashu(e, "lnbc")).preimage)
})

test("payZap: the chosen wallet pays; a chosen built-in wallet never falls back to NWC", async () => {
  let nwcPaid = 0, changed = 0
  const nwc = async () => { nwcPaid++; return "nwc-preimage" }
  assert.equal(await payZap({ status: "ready", conn: {}, payer: "nwc", cashu: true }, "lnbc", { nwc, cashu: async () => engine() }), "nwc-preimage")
  assert.equal(await payZap({ status: "ready", conn: {}, payer: "cashu", cashu: true }, "lnbc", { nwc, cashu: async () => engine(), changed: () => changed++ }), "ab".repeat(32))
  await new Promise(r => setTimeout(r, 0))
  assert.equal(changed, 1, "the Vault copy is brought up to date after a built-in payment")
  await assert.rejects(payZap({ status: "ready", conn: {}, payer: "cashu", cashu: true }, "lnbc", { nwc, cashu: async () => engine({ perMint: {} }) }),
    e => e.code === "not_enough" && /doesn't have enough sats/.test(e.message))
  await assert.rejects(payZap({ status: "ready", conn: {}, payer: "cashu", cashu: true }, "lnbc", { nwc, cashu: async () => { throw new Error("no engine") } }), { code: "no_wallet" })
  assert.equal(nwcPaid, 1)
  const pend = await payZap({ payer: "cashu" }, "lnbc", { nwc, cashu: async () => engine({ melt: () => new CashuError("p", "pending") }) }).catch(e => e)
  assert.equal(pend.mayStillSettle, true)
  await assert.rejects(payZap({ status: "none", payer: null }, "lnbc", { nwc, cashu: async () => engine() }), /Connect a wallet first/)
})

import { oneAtATime } from "../src/net/cashu/one-at-a-time.js"
import { holdCashuLock, OTHER_TAB } from "../src/net/cashu/engine.js"

test("Vault syncs run one at a time per account, with one more pass for changes meanwhile (Tron M1)", async () => {
  let live = 0, most = 0, passes = 0, release
  const pass = async () => { live++; most = Math.max(most, live); passes++; await new Promise(r => (release = r)); live--; return passes }
  const a = oneAtATime("me", pass), b = oneAtATime("me", pass), c = oneAtATime("me", pass)
  await new Promise(r => setTimeout(r, 0)); release()
  await new Promise(r => setTimeout(r, 0)); release()
  assert.deepEqual(await Promise.all([a, b, c]), [2, 2, 2])
  assert.equal(most, 1, "never two passes at once")
  assert.equal(passes, 2, "the calls during the first share one more pass")
  const other = oneAtATime("you", async () => "x")
  assert.equal(await other, "x")
})

test("one tab owns the engine: a second is refused, and no Web Locks means no wallet (Tron M2)", async () => {
  const held = new Set()
  const locks = { request: async (name, opts, cb) => { if (held.has(name)) return cb(null); held.add(name); return cb({ name }) } }
  await holdCashuLock("a", { locks })
  await assert.rejects(holdCashuLock("a", { locks }), e => e.code === "other_tab" && e.message === OTHER_TAB)
  await holdCashuLock("b", { locks })
  await assert.rejects(holdCashuLock("a", { locks: null }), { code: "no_locks" })
})


test("a stored built-in choice pays from the built-in wallet even before it is found or in another tab; NWC is never used (Tron)", async () => {
  const payer = payerOf({ nwc: true, cashu: false, stored: "cashu" })
  const wallet = { status: "ready", conn: {}, cashu: false, payer }
  assert.equal(canPay(wallet), true)
  let nwcCalls = 0
  const nwc = async () => { nwcCalls++; return "pre" }
  await assert.rejects(payZap(wallet, "lnbc1", { nwc, cashu: async () => { throw new CashuError(OTHER_TAB, "other_tab") } }),
    e => e.code === "other_tab" && e.message === OTHER_TAB)
  await assert.rejects(payZap(wallet, "lnbc1", { nwc, cashu: async () => { throw new Error("not found") } }), e => e.code === "no_wallet")
  assert.equal(nwcCalls, 0)
})
