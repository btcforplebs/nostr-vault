// One payment per invoice, kept across a reload (net/message-paid.js): written down before the wallet is asked, by payment
// hash, with nothing else about the invoice. Made-up invoices, pretend payments. A "page" here is the module loaded
// afresh; only localStorage and the locks are shared, as between a page and its reload, or two tabs.
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { invoiceWithHash } from "./support/paid-invoice.mjs"
import { WalletError, WalletTimeout } from "../src/net/wallet.js"
import { forgetAccountKeys } from "../src/haven/vault.js"
import { saveSession } from "../src/session.js"

const kept = new Map()
let full = false
globalThis.localStorage = {
  getItem: k => kept.get(String(k)) ?? null, removeItem: k => { kept.delete(String(k)) }, key: i => [...kept.keys()][i] ?? null, get length() { return kept.size },
  setItem: (k, v) => { if (full) throw new Error("full"); kept.set(String(k), String(v)) },
}
let questions = [], answer = false, pages = 0, nth = 0
globalThis.confirm = q => { questions.push(q); return answer }
const page = () => import(`../src/net/message-paid.js?page=${++pages}`)
const ME = "a".repeat(64), OTHER = "b".repeat(64), now = () => Math.floor(Date.now() / 1000)
const signIn = pubkey => saveSession({ method: "nip07", pubkey }, localStorage)
const hash = () => (++nth).toString(16).padStart(64, "0")
const inv = (h = hash(), at = now() - 60, lasts = 3600) => invoiceWithHash(h, "lnbc210n", { at, lasts })
const mine = () => [...kept.keys()].filter(k => k.startsWith("nv-invoice-paid"))
const never = () => new Promise(() => {}), no = e => async () => { throw e }
const until = async (what, why) => { for (let i = 0; i < 200; i++) { if (what()) return; await new Promise(r => setTimeout(r, 1)) } assert.fail(why) }
beforeEach(() => { kept.clear(); full = false; questions = []; answer = false; signIn(ME) })

test("a page reloaded mid-payment shows no Pay, and pays nothing: it was written down before the wallet was asked", async () => {
  const a = await page(), i = inv()
  let atAsk
  a.payOnce(i, () => { atAsk = mine().length; return never() }).catch(() => {})
  assert.equal(a.paidState(i), "paying", "at once")
  await until(() => atAsk != null, "the wallet was never asked"); assert.equal(atAsk, 1)
  const b = await page()
  assert.equal(b.paidState(i), "unsure")
  let calls = 0
  await assert.rejects(b.payOnce(i, async () => { calls++ }), /being paid|may already be paid/); assert.equal(calls, 0)
})

test("after a reload: paid and unclear stay, a definite failure can be paid again", async () => {
  const a = await page(), paid = inv(), late = inv(), odd = inv(), failed = inv(), offline = inv()
  await a.payOnce(paid, async () => ({}))
  for (const [i, e] of [[late, new WalletTimeout("late")], [odd, new WalletError("OTHER", "hm")], [failed, new WalletError("PAYMENT_FAILED", "no")], [offline, new Error("Couldn't reach your wallet's relay.")]]) await assert.rejects(a.payOnce(i, no(e)), x => x === e)
  const b = await page(), want = [[paid, "paid"], [late, "unsure"], [odd, "unsure"], [failed, ""], [offline, ""]]
  for (const p of [a, b]) assert.deepEqual(want.map(([i]) => p.paidState(i)), want.map(w => w[1]))
  await assert.rejects(b.payOnce(paid, never), /already paid/); await assert.rejects(b.payOnce(late, never), /may already be paid.*Check History/)
  await b.payOnce(failed, async () => ({})); assert.equal(b.paidState(failed), "paid")
})

test("only the payment hash, the state and dates are kept, under the account's key", async () => {
  const h = hash(), i = inv(h), a = await page()
  await a.payOnce(i, no(new WalletTimeout("late"))).catch(() => {})
  assert.deepEqual(mine(), [`nv-invoice-paid:${h}:${ME}`])
  const v = JSON.parse(kept.get(mine()[0]))
  assert.deepEqual(Object.keys(v).sort(), ["at", "expires", "state"]); assert.equal(v.state, "unsure"); assert.equal(v.expires, now() - 60 + 3600)
  assert.ok(![...kept.values()].join().includes("lnbc"))
})

test("the same invoice in capitals is the same one, and another account in this browser doesn't pay it either", async () => {
  const i = inv(), a = await page()
  await a.payOnce(i, async () => ({}))
  assert.equal(a.paidState(i.toUpperCase()), "paid")
  signIn(OTHER)
  assert.equal((await page()).paidState(i), "paid")
})

test("an unclear one stays until its invoice expires, and longer; old ones are dropped in time", async () => {
  const day = 86400, soon = inv(hash(), now() - 60, 90 * day), a = await page()
  await a.payOnce(soon, no(new WalletTimeout("late"))).catch(() => {})
  const real = Date.now
  try {
    Date.now = () => real() + 89 * day * 1000
    assert.equal((await page()).paidState(soon), "unsure")
    await (await page()).payOnce(inv(), async () => ({})); assert.equal(mine().length, 2, "not dropped before it expires")
    Date.now = () => real() + 200 * day * 1000
    const later = await page()
    await later.payOnce(inv(), async () => ({})); assert.equal(mine().length, 1)
  } finally { Date.now = real }
})

test("signing out clears it, and a payment still under way doesn't write it back", async () => {
  const i = inv(), a = await page()
  let done
  const p = a.payOnce(i, () => new Promise(r => { done = r }))
  await until(() => done, "not asked"); assert.equal(mine().length, 1)
  forgetAccountKeys(ME, { storage: localStorage, session: { getItem: () => null, setItem() {}, removeItem() {} } })
  assert.equal(mine().length, 0)
  done({}); await p
  assert.equal(mine().length, 0); assert.equal((await page()).paidState(i), "")
})

test("a browser that can't save says so and asks first; a no pays nothing, a yes is remembered while the page is open", async () => {
  const i = inv(), a = await page()
  let calls = 0
  full = true
  await assert.rejects(a.payOnce(i, async () => { calls++ }), /Not sent/); assert.equal(calls, 0); assert.equal(a.paidState(i), "")
  assert.equal(questions.length, 1); assert.match(questions[0], /can't save/)
  answer = true
  await a.payOnce(i, async () => { calls++ }); assert.equal(calls, 1); assert.equal(a.paidState(i), "paid")
  await assert.rejects(a.payOnce(i, never), /already paid/)
})

test("two tabs at once make one payment, and one tab hears what the other did", async () => {
  const listeners = new Set(), had = globalThis.addEventListener
  globalThis.addEventListener = (type, f) => { if (type === "storage") listeners.add(f) }
  try {
    const a = await page(), b = await page(), i = inv()
    let calls = 0, done
    const pay = () => { calls++; return new Promise(r => { done = r }) }
    const both = Promise.allSettled([a.payOnce(i, pay), b.payOnce(i, pay)])
    await until(() => done, "not asked"); await new Promise(r => setTimeout(r, 5)); done({})
    assert.deepEqual((await both).map(r => r.status).sort(), ["fulfilled", "rejected"]); assert.equal(calls, 1)
    assert.deepEqual([a.paidState(i), b.paidState(i)], ["paid", "paid"])
    let heard = 0
    b.onPaidState(() => { heard++ })
    for (const f of listeners) { f({ key: mine()[0] }); f({ key: "nv-other" }) }
    assert.equal(heard, 1)
  } finally { globalThis.addEventListener = had }
})

test("an entry that doesn't read counts as maybe paid, and storage that can't be read doesn't break a card", async () => {
  const a = await page(), h = hash(), i = inv(h)
  for (const v of ["", "null", "[]", "{", '{"state":"x"}', '{"state":"paid"}']) { kept.set(`nv-invoice-paid:${h}:${ME}`, v); assert.equal(a.paidState(i), v.includes("paid") ? "paid" : "unsure", v) }
  const real = localStorage.key
  localStorage.key = () => { throw new Error("no") }
  try { assert.equal(a.paidState(i), "") } finally { localStorage.key = real }
})
