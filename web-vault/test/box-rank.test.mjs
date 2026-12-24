// The box's own ranking, brought to the page by itself (src/box/box-rank.js): who asks, when, what is kept, and what
// the sheet says when there is none. Made-up keys; a fake box that signs and sends nothing.
import test from "node:test"
import assert from "node:assert/strict"
import { boxRankCheck, startBoxRank, boxRank, boxRankSays, isBoxRank, FRESH_S } from "../src/box/box-rank.js"
import { rankApi } from "../src/box/api-rank.js"
import { rankCopyFor, setRankCopy, useRankDisk } from "../src/net/rank-copy-store.js"
import { rankFixture } from "../tools/rank-fixture.mjs"

const ME = "a".repeat(64), OTHER = "b".repeat(64), NOW = 1795700000
const file = (more = {}) => ({ ...rankFixture({ account: ME, builtAt: NOW - 100 }), ...more })
const memDisk = () => { const m = new Map(); return { m, read: async a => m.get(a) ?? null, write: async (a, t) => { t === null ? m.delete(a) : m.set(a, t) } } }
const wait = ms => new Promise(r => setTimeout(r, ms))
function accountOf(state) {
  const subs = new Set()
  const a = { state, error: null, checks: 0, async check() { a.checks++ }, subscribe(f) { subs.add(f); return () => subs.delete(f) }, set(s) { a.state = s; for (const f of subs) f(a) } }
  return a
}
/** `answer`: what the box says, or a function of `since`. */
function setup(answer, { state = "first", kept, now = NOW } = {}) {
  const disk = memDisk(), asked = []
  if (kept) disk.m.set(ME, JSON.stringify(kept))
  useRankDisk(disk); setRankCopy(ME, null)
  const api = { trustRank: async since => { asked.push(since); const a = typeof answer === "function" ? answer(since) : answer; if (a instanceof Error) throw a; return a } }
  const account = accountOf(state)
  return { disk, asked, api, account, rank: boxRankCheck({ api, account, pubkey: ME, now: () => now }) }
}

test("the box's ranking is shown and kept, and the next page has it without asking", async () => {
  const s = setup({ state: "ready", builtAt: NOW - 100, ranking: file() })
  await s.rank.checkIfOld()
  assert.equal(s.rank.now.state, "ready")
  assert.equal(rankCopyFor(ME).builtAt, NOW - 100)
  assert.deepEqual(s.asked, [0])
  useRankDisk(s.disk) // a new page
  await s.rank.checkIfOld()
  assert.equal(rankCopyFor(ME).globe.size > 0, true)
  assert.deepEqual(s.asked, [0], "a ranking from today isn't asked about")
})

test("an older one is asked about with its date, and stays when the box has nothing newer", async () => {
  const old = file({ builtAt: NOW - FRESH_S })
  const s = setup(since => ({ state: "same", builtAt: since }), { kept: old })
  await s.rank.checkIfOld()
  assert.deepEqual(s.asked, [old.builtAt])
  assert.equal(s.rank.now.state, "same")
  assert.equal(rankCopyFor(ME).builtAt, old.builtAt)
})

test("none, damaged, too big, another account's or a failed call: said in words, and the ranking here stays", async () => {
  const old = file({ builtAt: NOW - 3 * FRESH_S })
  for (const [answer, state, words] of [
    [{ state: "none", why: "working" }, "none", /still working out your ranking/],
    [{ state: "none", why: "off" }, "none", /turned off on this box/],
    [{ state: "none", why: "" }, "none", /hasn't worked out your ranking yet/],
    [{ state: "damaged" }, "damaged", /is damaged, so it wasn't used/],
    [{ state: "tooBig" }, "tooBig", /too big for this page/],
    [{ state: "ready", ranking: file({ account: OTHER }) }, "damaged", /damaged/],
    [{ state: "ready", ranking: file({ version: 3 }) }, "damaged", /damaged/],
    [{ state: "ready", ranking: file({ people: [[ME, 101, 2]] }) }, "damaged", /damaged/],
    [{ state: "ready", ranking: undefined }, "damaged", /damaged/],
    [{ state: "ready", ranking: file({ builtAt: NOW + 301 }) }, "future", /dated in the future/],
    [new Error("The box answered 500"), "failed", /Couldn't get the ranking from your box: The box answered 500/],
  ]) {
    const s = setup(answer, { kept: old })
    await s.rank.checkIfOld()
    assert.equal(s.rank.now.state, state)
    assert.match(boxRankSays(s.rank.now, false), words)
    assert.match(boxRankSays(s.rank.now, true), /The ranking you had is still here\.$/)
    assert.equal(rankCopyFor(ME)?.builtAt, old.builtAt, JSON.stringify(answer))
    assert.equal(rankCopyFor(OTHER), null)
    assert.equal(isBoxRank(s.rank.now, rankCopyFor(ME)), false, "a file can be added or removed")
  }
})

test("only the box's first account asks; an added one is told, and neither it nor a stranger signs for it", async () => {
  for (const state of ["signedIn", "watchOnly", "none"]) {
    const s = setup({ state: "ready", ranking: file() }, { state })
    await s.rank.checkIfOld()
    assert.equal(s.rank.now.state, "notFirst")
    await s.rank.check()
    assert.deepEqual(s.asked, [])
    assert.match(boxRankSays(s.rank.now, false), /only to the account it was set up for/)
    assert.equal(rankCopyFor(ME), null)
  }
  const s = setup({}, { state: null })
  await s.rank.checkIfOld()
  assert.deepEqual([s.asked, s.account.checks], [[], 0], "the box didn't say: nothing more is asked by itself")
  await s.rank.check()
  assert.equal(s.rank.now.state, "failed")
  assert.deepEqual([s.asked, s.account.checks], [[], 1], "Check again asks who this is first")
})

test("an ask made before the box has said who this is waits for that answer, and doesn't ask it twice", async () => {
  const s = setup({ state: "none", why: "" })
  s.account.state = undefined
  const looked = s.rank.look()
  await wait(5)
  assert.deepEqual([s.asked, s.account.checks], [[], 0])
  s.account.set("signedIn")
  await looked
  assert.equal(s.rank.now.state, "notFirst")
  assert.deepEqual([s.asked, s.account.checks], [[], 0])
})

test("one ask at a time, and none lands after sign-out", async () => {
  let open
  const gate = new Promise(r => { open = r })
  const s = setup()
  s.api.trustRank = async since => { s.asked.push(since); await gate; return { state: "ready", ranking: file() } }
  const a = s.rank.check(), b = s.rank.check()
  await wait(5)
  assert.equal(s.rank.now.asking, true)
  s.rank.stop(); open()
  await Promise.all([a, b])
  assert.equal(s.asked.length, 1)
  assert.equal(rankCopyFor(ME), null)
  assert.equal(s.disk.m.size, 0)
})

test("the page asks by itself once the box says this is its first account, and stops with it", async t => {
  const s = setup({ state: "ready", ranking: file({ builtAt: Math.floor(Date.now() / 1000) }) }, { state: null })
  const stop = startBoxRank({ signer: {}, account: s.account, pubkey: ME, api: s.api, firstMs: 5, againMs: 20 })
  t.after(stop)
  await wait(40)
  assert.deepEqual(s.asked, [], "not before the box answers")
  s.account.set("first")
  await wait(80)
  assert.deepEqual(s.asked, [0], "once: today's ranking isn't asked about again")
  assert.ok(boxRank())
  stop()
  assert.equal(boxRank(), null)
})

test("a file newer than the box's can be removed; the box's own can't, since it would come back", () => {
  const copy = { builtAt: 10 }
  assert.equal(isBoxRank({ state: "same", builtAt: 10 }, copy), true)
  assert.equal(isBoxRank({ state: "same", builtAt: 9 }, copy), false)
  assert.equal(isBoxRank({ state: undefined, builtAt: 0 }, copy), true)
  assert.equal(isBoxRank({ state: "ready", builtAt: 10 }, null), false)
  assert.equal(boxRankSays({ state: "ready" }, true), null)
  assert.equal(boxRankSays({ state: "same" }, true), null)
})

test("the call carries the date of the ranking here", async () => {
  const calls = []
  await rankApi(async (...a) => { calls.push(a); return {} }).trustRank(42, 7)
  assert.deepEqual(calls, [["GET", "trust-rank?since=42&t=7"]])
})
