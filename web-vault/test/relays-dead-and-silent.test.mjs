// Settings › Relays W1 + perf 1 (Tidy's relays bug review and Trix's perf review, 2026-11-28): a list whose relays are
// mostly dead can still be edited, read-only inbox relays don't count, a new account can save a first list with one
// default down, and one relay that never answers no longer holds the page or Save for its whole timeout.
// Throwaway keys and stubbed relay answers: nothing is published, no relay is contacted.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { latestList, publishList, sendList, publishedLine, ListNotSaved } from "../src/net/list-edit.js"

const SK = generateSecretKey(), ME = getPublicKey(SK)
const list = (created_at, tags, kind = 10002) => finalizeEvent({ kind, content: "", tags, created_at }, SK)
const ctxWith = (relays, outbox = []) => {
  const stored = []
  return {
    stored,
    session: { pubkey: ME },
    account: { relays },
    signer: { signEvent: async t => finalizeEvent(t, SK) },
    vault: { outbox: { query: async () => outbox, event: async ev => { stored.push(ev); return { ok: true } } } },
  }
}
const says = events => ({ events, answered: true, connected: true })
const dead = { events: [], answered: false, connected: false } // socket failed
const silent = ms => new Promise(r => setTimeout(() => r({ events: [], answered: false, connected: true }), ms)) // open, never an EOSE
const tick = () => new Promise(r => setTimeout(r, 0))

test("W1a: a 10002 whose relays are mostly dead can still be edited, to remove the dead ones", async () => {
  const urls = ["wss://good.example", "wss://gone1.example", "wss://gone2.example"]
  const mine = list(100, urls.map(u => ["r", u]))
  const ctx = ctxWith({ read: urls, write: urls, listed: urls }, [mine])
  const r = await latestList(ctx, 10002, { online: true, ask: async relay => /gone/.test(relay) ? dead : says([mine]) })
  assert.deepEqual([r.event.id, r.checked, r.asked, r.reached, r.answered], [mine.id, true, 3, 1, 1])
  // The same with purplepag.es down too, or the others silent: a relay list found on any relay is known (Logen
  // 2026-12-16, 98fe1822, overriding "one answer alone is never enough" for 10002 and 10050).
  const alone = await latestList(ctx, 10002, { online: true, ask: async relay => /gone|purplepag/.test(relay) ? dead : says([mine]) })
  assert.equal(alone.checked, true)
  const slow = await latestList(ctx, 10002, { online: true, ask: async relay => /gone/.test(relay) ? silent(5) : says([mine]) })
  assert.equal(slow.checked, true)
  // Other lists keep the old rule: silent is not dead, it may hold a newer copy.
  const media = list(100, [["server", "https://m.example"]], 10063)
  const slowMedia = await latestList(ctxWith({ read: urls, write: urls, listed: urls }), 10063, { online: true, ask: async relay => /gone/.test(relay) ? silent(5) : says([media]) })
  assert.equal(slowMedia.checked, false)
})

test("W1a: \"no list\" still needs every own relay, dead ones too: one reached relay plus purplepag.es is not enough", async () => {
  // Tron's review of PR 2748: the one-reached-relay index exception applies only to a found copy. A dead relay may
  // hold the only copy, so signing a first list over it is the PR 2611 wipe.
  const urls = ["wss://good.example", "wss://gone1.example", "wss://gone2.example"]
  const ctx = ctxWith({ read: urls, write: urls, listed: urls })
  for (const kind of [10002, 10050, 10063]) {
    const r = await latestList(ctx, kind, { online: true, ask: async relay => /gone/.test(relay) ? dead : says([]) })
    assert.deepEqual([kind, r.event, r.checked, r.asked, r.reached, r.answered], [kind, undefined, false, 3, 1, 1])
  }
})

test("W1b: read-only inbox relays that never hold the 10002 don't count", async () => {
  const mine = list(100, [["r", "wss://out.example", "write"], ["r", "wss://inbox1.example", "read"], ["r", "wss://inbox2.example", "read"]])
  const ctx = ctxWith({ read: ["wss://inbox1.example", "wss://inbox2.example"], write: ["wss://out.example"], listed: ["wss://out.example"] }, [mine])
  const r = await latestList(ctx, 10002, { online: true, ask: async relay => /inbox/.test(relay) ? silent(5) : says([mine]) })
  assert.deepEqual([r.checked, r.asked, r.answered], [true, 1, 1])
})

test("W1c: a first relay list can be saved while one default relay is down, not while one is silent", async () => {
  const D = ["wss://relay.primal.net", "wss://relay.damus.io", "wss://relay.snort.social", "wss://relay.btcforplebs.com"]
  const ctx = ctxWith({ read: D, write: D, listed: [] })
  const r = await latestList(ctx, 10002, { online: true, ask: async relay => relay === "wss://relay.btcforplebs.com" ? dead : says([]) })
  assert.deepEqual([r.event, r.checked, r.answered, r.reached, r.noRelayList], [undefined, true, 3, 3, false])
  const held = await latestList(ctx, 10002, { online: true, ask: async relay => relay === "wss://relay.btcforplebs.com" ? silent(5) : says([]) })
  assert.equal(held.checked, false, "a default that connected and said nothing may hold the list")
  // Other lists still need a 10002: the defaults never stand in for them.
  const dm = await latestList(ctx, 10050, { online: true, ask: async () => says([]) })
  assert.deepEqual([dm.checked, dm.noRelayList], [false, true])
})

test("perf 1: one silent relay doesn't hold the list: known as soon as the others answer, its late copy kept for Save", async () => {
  const own = ["wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example", "wss://hang.example"]
  const mine = list(100, own.map(u => ["r", u]))
  const later = list(200, [["r", "wss://a.example"]])
  const ctx = ctxWith({ read: own, write: own, listed: own }, [mine])
  let release
  const hang = new Promise(r => { release = r })
  const seen = []
  const t0 = Date.now()
  const r = await latestList(ctx, 10002, { online: true, on: x => seen.push(x.event.created_at), ask: async relay => relay === "wss://hang.example" ? hang : says([mine]) })
  assert.ok(Date.now() - t0 < 500, `took ${Date.now() - t0} ms`)
  assert.deepEqual([r.event.id, r.checked, r.answered, r.reached], [mine.id, true, 3, 5], "known at 3 of 5, the majority")
  // The silent relay finally sends a newer copy: kept in Haven, but the page that's editing isn't redrawn under it.
  release(says([later]))
  await tick(); await tick()
  assert.deepEqual(ctx.stored.map(e => e.id), [later.id])
  assert.deepEqual(seen, [100])
  // 2 of 5 answering is not a majority, but the copy was found on a relay: known once the others had their grace
  // time to send a newer one (Logen 2026-12-16); it still waits for them up to then.
  let done = false
  const p = latestList(ctx, 10002, { online: true, graceMs: 200, ask: async relay => /[ab]\.example|purplepag/.test(relay) ? says([mine]) : silent(30) }).then(x => { done = true; return x })
  await tick(); await tick()
  assert.equal(done, false)
  assert.equal((await p).checked, true)
})

test("perf 1: Save doesn't wait for a relay that never sends its OK; it says how many are still sending", async t => {
  const out = await sendList(["wss://a", "wss://b", "wss://hang"], [Promise.resolve(""), Promise.reject(new Error("blocked: no")), new Promise(() => {})], { graceMs: 20 })
  assert.deepEqual(out.map(r => [r.url, r.ok, !!r.pending]), [["wss://a", true, false], ["wss://b", false, false], ["wss://hang", false, true]])
  assert.equal(publishedLine(out), "Published to 1 of 3 relays (1 still sending).")
  // None took it yet: it keeps waiting, so "no relay took it" is never said early.
  let late
  const p = sendList(["wss://x"], [new Promise(r => { late = r })], { graceMs: 1 })
  await new Promise(r => setTimeout(r, 20))
  late("")
  assert.deepEqual((await p).map(r => r.ok), [true])
  assert.equal(publishedLine([{ ok: true }, { ok: false }]), "Published to 1 of 2 relays.")
  // Through publishList: one relay hangs, the call returns in the grace time.
  const own = ["wss://a.example", "wss://b.example"]
  const prev = list(100, own.map(u => ["r", u]))
  const ctx = ctxWith({ read: own, write: own, listed: own })
  t.mock.method(pool, "publish", urls => urls.map(u => u === "wss://b.example" ? new Promise(() => {}) : Promise.resolve("")))
  const t0 = Date.now()
  const { relays } = await publishList(ctx, 10002, [["r", "wss://a.example"]], { previous: prev, latest: async () => ({ event: prev, checked: true }), graceMs: 30 })
  assert.ok(Date.now() - t0 < 500, `took ${Date.now() - t0} ms`)
  assert.equal(relays.find(r => r.url === "wss://b.example").pending, true)
  // Nobody took it: still an error.
  t.mock.method(pool, "publish", urls => urls.map(() => Promise.reject(new Error("no"))))
  await assert.rejects(publishList(ctx, 10002, [["r", "wss://a.example"]], { previous: prev, latest: async () => ({ event: prev, checked: true }), graceMs: 1 }), /No relay took it/)
  assert.ok(ListNotSaved)
})
