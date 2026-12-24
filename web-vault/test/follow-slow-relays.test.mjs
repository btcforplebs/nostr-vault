// Follow with slow, silent or refusing relays (bad relays, item 6): once more than half of all the account's own relays
// hold the same newest list, the rest get a grace instead of 6 s each. The guard is as strong: anything short of that
// waits for every relay, as before. Fake relays only.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { askRelay, findLatestList, followsOf, setFollow } from "../src/net/follows.js"
import { pool } from "../src/net/pool.js"

const pk = () => getPublicKey(generateSecretKey())
const nowS = () => Math.floor(Date.now() / 1000)
const OWN = ["wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example"]
const SLOW = 400, GRACE = 50 // ms
const people = Array.from({ length: 12 }, pk)

function account() {
  const sk = generateSecretKey(), pubkey = getPublicKey(sk), saved = [], published = [], signed = []
  const list = (n, ago) => finalizeEvent({ kind: 3, created_at: nowS() - ago, tags: people.slice(0, n).map(p => ["p", p]), content: "" }, sk)
  const vault = seed => ({ outbox: { query: async () => [...seed], event: async ev => { saved.push(ev); return { ok: true, message: "" } } } })
  /** `answers`: per own relay [ms, list | null] (its EOSE with that list or none) or "silent" (no EOSE, SLOW ms). */
  const ask = answers => async url => {
    const a = answers[OWN.indexOf(url)] ?? "silent" // purplepag.es: silent, so nothing here ends by "all answered"
    if (a === "silent") { await new Promise(r => setTimeout(r, SLOW)); return { events: [], answered: false, connected: true } }
    await new Promise(r => setTimeout(r, a[0]))
    return { events: a[1] ? [a[1]] : [], answered: true, connected: true }
  }
  const follow = async (answers, { held = [], target = pk(), sign = async t => finalizeEvent(t, sk), ...o } = {}) => {
    const t0 = Date.now()
    const r = await setFollow({ vault: vault(held), signer: { signEvent: async t => { signed.push(t); return sign(t) } }, pubkey, target, follow: true, readRelays: [], writeRelays: OWN, ownRelays: OWN,
      ask: ask(answers), graceMs: GRACE, publish: (urls, ev) => { published.push(ev); return urls.map(async () => "") }, ...o })
    return { ...r, ms: Date.now() - t0 }
  }
  return { sk, pubkey, list, follow, vault, ask, saved, published, signed }
}

test("3 of 4 own relays hold the same newest list: a silent fourth gets the grace, not its whole wait", async () => {
  const me = account(), l = me.list(12, 600), target = pk()
  const r = await me.follow([[1, l], [1, l], [5, l], "silent"], { target })
  assert.ok(r.ms >= GRACE - 5 && r.ms < SLOW - 50, `${r.ms} ms`)
  assert.deepEqual(followsOf(r.event), [...people, target], "built on the whole list")
})

test("a newer list inside the grace is the base", async () => {
  const me = account(), old = me.list(5, 600), fresh = me.list(12, 60)
  const r = await me.follow([[1, old], [1, old], [1, old], [25, fresh]])
  assert.equal(followsOf(r.event).length, 13)
})

test("half of the own relays is not enough: it waits for the slow ones, and builds on the newer list they send", async () => {
  const me = account(), old = me.list(5, 600), fresh = me.list(12, 60)
  const r = await me.follow([[1, old], [1, old], [200, fresh], "silent"])
  assert.equal(followsOf(r.event).length, 13)
  assert.ok(r.ms >= SLOW - 10, `${r.ms} ms`)
})

test("relays that answered without a list, or with an older one, don't count toward the early end", async () => {
  for (const third of [null, "older"]) {
    const me = account(), l = me.list(10, 600), fresh = me.list(12, 60)
    const r = await me.follow([[1, l], [1, l], [1, third && me.list(3, 9000)], [200, fresh]])
    assert.equal(followsOf(r.event).length, 13, String(third))
  }
})

test("a newer list held here or by the app, not on most relays yet: it waits for every relay", async () => {
  for (const where of ["held", "known"]) {
    const me = account(), old = me.list(5, 600), mine = me.list(8, 300), fresh = me.list(12, 60)
    const r = await me.follow([[1, old], [1, old], [1, old], [200, fresh]], where === "held" ? { held: [mine] } : { known: mine })
    assert.equal(followsOf(r.event).length, 13, where)
  }
})

test("an empty list on most relays never ends the wait early", async () => {
  const me = account(), empty = me.list(0, 60), full = me.list(12, 600)
  await assert.rejects(me.follow([[1, empty], [1, empty], [1, empty], [200, full]]), { code: "shrink" })
  assert.equal(me.published.length + me.signed.length + me.saved.length, 0)
})

test("no list on most relays never ends the wait early: a first list still needs every relay", async () => {
  const me = account()
  await assert.rejects(me.follow([[1, null], [1, null], [1, null], "silent"]), { code: "relays" })
  assert.equal(me.published.length + me.signed.length + me.saved.length, 0)
})

test("mostly bad relays: still refused, nothing signed, sent or saved", async () => {
  const me = account(), l = me.list(12, 600)
  await assert.rejects(me.follow([[1, l], "silent", "silent", "silent"]), { code: "oneAnswer" })
  await assert.rejects(me.follow([[1, l], [1, l], "silent", "silent"]), { code: "relays" })
  assert.equal(me.published.length + me.signed.length + me.saved.length, 0)
})

test("a newer list that comes in while the signer is asked stops the follow, and the next try is built on it", async () => {
  const me = account(), old = me.list(5, 600), fresh = me.list(12, 60), target = pk()
  const relays = [[1, old], [1, old], [1, old], [150, fresh]]
  const slowSign = async t => { await new Promise(r => setTimeout(r, 200)); return finalizeEvent(t, me.sk) }
  await assert.rejects(me.follow(relays, { sign: slowSign }), /Couldn.t follow\. A newer follow list just came in from one of your relays\. Nothing changed\. Try again\./)
  assert.equal(me.signed.length, 1)
  assert.equal(me.published.length + me.saved.length, 0, "not sent, and not saved as if it had been")
  const r = await me.follow([[1, old], [1, old], [1, old], "silent"], { target })
  assert.deepEqual(followsOf(r.event), [...people, target])
})

test("a late copy that isn't newer, isn't yours or isn't validly signed changes nothing", async () => {
  const me = account(), l = me.list(12, 600), other = account().list(3, 1)
  for (const bad of [me.list(5, 9000), other, { ...me.list(5, 1), tags: [] }]) {
    const n = me.published.length
    await me.follow([[1, l], [1, l], [1, l], [80, bad]], { sign: async t => { await new Promise(r => setTimeout(r, 120)); return finalizeEvent(t, me.sk) } })
    assert.equal(me.published.length, n + 1)
  }
})

test("other uses of the lookup (backup, unfollow all) still wait for every relay", async () => {
  const me = account(), old = me.list(5, 600), fresh = me.list(12, 60)
  const r = await findLatestList({ vault: me.vault([]), pubkey: me.pubkey, relays: OWN, ask: me.ask([[1, old], [1, old], [1, old], [200, fresh]]) })
  assert.equal(followsOf(r.base).length, 12)
  assert.equal(r.answered, 4)
})

test("askRelay: a relay that refuses or drops the request is no answer, at once", async t => {
  const l = account().list(2, 60)
  t.mock.method(pool, "ensureRelay", async () => ({ subscribe: (_f, p) => { const sub = { close() { p.onclose?.("closed by caller") } }; setTimeout(() => { p.onevent(l); p.onclose("rate-limited: slow down") }, 5); return sub } }))
  const t0 = Date.now()
  assert.deepEqual(await askRelay("wss://a.example", { kinds: [3] }, 3000), { events: [l], answered: false, connected: true })
  assert.ok(Date.now() - t0 < 1000)
})
