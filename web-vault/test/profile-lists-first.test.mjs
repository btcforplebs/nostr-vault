// Profile load audit 2026-12-07 #1: their relay list is used from the first 10002 back, not after the slowest relay,
// and lists heard before are used at once while a fresh copy is asked for behind them.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { askUntil, fetchPersonLists, forgetLists, LIST_GRACE_MS } from "../src/net/person.js"
import { followsOf } from "../src/net/follows.js"
import { pool } from "../src/net/pool.js"

const sleep = ms => new Promise(r => setTimeout(r, ms))
const them = generateSecretKey(), pk = getPublicKey(them)
const rl = (at, url) => finalizeEvent({ kind: 10002, created_at: at, tags: [["r", url, "write"]], content: "" }, them)
const k3 = (at, p) => finalizeEvent({ kind: 3, created_at: at, tags: [["p", p]], content: "" }, them)

// A fake subscribeEose: each [ms, event] lands at its time; the ask closes at `closeAt` (a relay that never sends EOSE
// holds it to maxWait).
const fakeSub = (script, closeAt) => (relays, filter, p) => {
  for (const [ms, ev] of script) setTimeout(() => p.onevent(ev), ms)
  setTimeout(() => p.onclose([]), closeAt)
  return { close() {} }
}

test("askUntil answers LIST_GRACE_MS after enough came back, not when the slowest relay ends", async () => {
  const t0 = Date.now()
  let rest = null, early = false
  const got = await askUntil([], {}, { enough: evs => evs.some(e => e.kind === 10002), rest: evs => { rest = evs }, early: () => { early = true },
    subscribe: fakeSub([[20, rl(1, "wss://a.example")], [60, rl(2, "wss://b.example")], [600, k3(3, "x".repeat(64))]], 1000) })
  const took = Date.now() - t0
  assert.ok(took < 20 + LIST_GRACE_MS + 150, `answered at ${took} ms`)
  assert.equal(got.length, 2, "the newer 10002 inside the grace is in")
  assert.ok(early)
  assert.equal(rest, null, "the rest comes once the ask ends")
  await sleep(1100)
  assert.equal(rest.length, 3)
})

test("askUntil with nothing enough waits for the end, as querySync did", async () => {
  let early = false
  const got = await askUntil([], {}, { enough: () => false, early: () => { early = true }, subscribe: fakeSub([[10, k3(1, "y".repeat(64))]], 80) })
  assert.equal(got.length, 1)
  assert.equal(early, false)
})

test("their lists: first 10002 wins; a slow kind 3 arrives through fresh; a reopen uses the kept lists at once", async () => {
  forgetLists()
  const orig = pool.subscribeEose
  const me = getPublicKey(generateSecretKey())
  let asks = 0, heard = 0
  pool.subscribeEose = (r, f, p) => {
    asks++
    return fakeSub([[30, rl(5, "wss://theirs.example")], [700, k3(6, me)]], 1500)(r, f, { ...p, onevent: ev => { heard++; p.onevent(ev) } })
  }
  try {
    const t0 = Date.now()
    const l = await fetchPersonLists(pk, [])
    assert.ok(Date.now() - t0 < 30 + LIST_GRACE_MS + 150, "not held to the slow relay")
    assert.deepEqual(l.relays.write, ["wss://theirs.example"])
    assert.equal(l.contacts, undefined)
    const f = await l.fresh
    assert.ok(followsOf(f.contacts).includes(me), "the kind 3 came through fresh")
    // Reopen: the kept lists (with the kind 3) at once, asked again behind them.
    // Judged by what the relay had sent, not by a clock: a busy machine took over 20 ms with nothing wrong.
    heard = 0
    const again = await fetchPersonLists(pk, [])
    assert.equal(heard, 0, "kept lists answer before the relay does")
    assert.deepEqual(again.relays.write, ["wss://theirs.example"])
    assert.ok(followsOf(again.contacts).includes(me))
    assert.equal(asks, 2, "asked again behind the kept copy")
    assert.ok((await again.fresh).found)
  } finally { pool.subscribeEose = orig; forgetLists() }
})

test("W3: a revisit whose fresh ask hears the 10002 first keeps their follow list, then takes the late kind 3", async () => {
  forgetLists()
  const orig = pool.subscribeEose
  const me = getPublicKey(generateSecretKey()), other = getPublicKey(generateSecretKey())
  try {
    // First visit: both lists come back.
    pool.subscribeEose = fakeSub([[10, rl(5, "wss://theirs.example")], [20, k3(6, me)]], 100)
    await (await fetchPersonLists(pk, [])).fresh
    // Revisit: the 10002 lands early, the kind 3 (a newer one) only after the answer.
    pool.subscribeEose = fakeSub([[10, rl(7, "wss://theirs.example")], [700, k3(8, other)]], 1200)
    const again = await fetchPersonLists(pk, [])
    assert.ok(followsOf(again.contacts).includes(me), "kept lists at once")
    const f = await again.fresh
    assert.ok(f.contacts, "fresh never drops the follow list")
    assert.ok(followsOf(f.contacts).includes(other), "the late kind 3 arrives through fresh")
    // And what is kept for the next visit still has it.
    const third = await fetchPersonLists(pk, [])
    assert.ok(followsOf(third.contacts).includes(other))
    await third.fresh
  } finally { pool.subscribeEose = orig; forgetLists() }
})
