// What tags the user comes in live, not on the next minute's poll (RT-1); the Vault list has one poller, not two
// (V-W3); a poll finds its sockets still open (V-W4). Bug+perf board 12-05. Fake relays and stores: nothing published.
import test from "node:test"
import assert from "node:assert/strict"
import { watchMentions, addRoundWork, onRound, roundWork, roundDone } from "../src/net/notify-live.js"
import { pollDelay, POLL_MS, HIDDEN_POLL_MS, LIVE_POLL_MS } from "../src/net/notify-watch.js"
import { RELAY_IDLE_MS, pool } from "../src/net/pool.js"

const ME = "a".repeat(64), BOB = "b".repeat(64)
let n = 0
const ev = (kind = 1, tags = [["p", ME]]) => ({ id: (++n).toString(16).padStart(64, "0"), kind, pubkey: BOB, created_at: Math.floor(Date.now() / 1000), tags, content: "", sig: "" })
const fakeSub = () => {
  const s = { filters: [], params: null, closed: 0 }
  s.subscribe = (urls, filter, params) => { s.filters.push(filter); s.params = params; return { close: () => { s.closed++ } } }
  return s
}
const inbox = () => { const held = []; return { held, inbox: { event: async e => { held.push(e); return { ok: true } } } } }

test("one live REQ for what tags the user; each arrival is kept in Haven's inbox and handed on within a batch", async () => {
  const s = fakeSub(), { held, inbox: box } = inbox(), got = []
  const w = watchMentions({ vault: { inbox: box }, me: ME, relays: ["wss://a", "wss://b"], subscribe: s.subscribe, batchMs: 5, onArrive: evs => got.push(...evs) })
  assert.equal(s.filters.length, 1, "one REQ")
  assert.deepEqual(s.filters[0]["#p"], [ME])
  assert.ok(s.filters[0].kinds.includes(1) && s.filters[0].kinds.includes(7) && s.filters[0].kinds.includes(9735))
  assert.ok(s.filters[0].since > 0, "from now on: the poll covers what came before")
  const reply = ev(1)
  s.params.onevent(reply)
  s.params.onevent(reply) // the same from another relay
  s.params.onevent(ev(1, [["p", BOB]])) // not about the user
  await new Promise(r => setTimeout(r, 30))
  assert.deepEqual(got.map(e => e.id), [reply.id])
  assert.deepEqual(held.map(e => e.id), [reply.id])
  w.close()
  assert.equal(s.closed, 1)
})

test("a zap receipt comes in live only once checked; a forged one is neither kept nor shown", async () => {
  const s = fakeSub(), { held, inbox: box } = inbox(), got = []
  const good = ev(9735), forged = ev(9735)
  watchMentions({ vault: { inbox: box }, me: ME, relays: ["wss://a"], subscribe: s.subscribe, batchMs: 5, onArrive: evs => got.push(...evs), trust: async evs => evs.filter(e => e.id === good.id) })
  s.params.onevent(good); s.params.onevent(forged)
  await new Promise(r => setTimeout(r, 30))
  assert.deepEqual(got.map(e => e.id), [good.id])
  assert.deepEqual(held.map(e => e.id), [good.id])
})

test("up() is true once the relays answered EOSE and false once they all closed it", () => {
  const s = fakeSub()
  const w = watchMentions({ vault: {}, me: ME, relays: ["wss://a"], subscribe: s.subscribe, retryMs: 10_000_000, onArrive: () => {} })
  assert.equal(w.up(), false)
  s.params.oneose()
  assert.equal(w.up(), true)
  s.params.onclose(["gone"])
  assert.equal(w.up(), false)
  w.close()
})

test("while the live REQ is up the poll is only its fallback; seen and hidden as before otherwise", () => {
  assert.equal(pollDelay(false), POLL_MS)
  assert.equal(pollDelay(true), HIDDEN_POLL_MS)
  assert.equal(pollDelay(false, true), LIVE_POLL_MS)
  assert.ok(LIVE_POLL_MS >= 5 * POLL_MS)
})

test("one poller: the Vault list's asks ride on the notify round, and it hears when the round is filed", async () => {
  const ran = [], heard = []
  const off = addRoundWork(async () => { ran.push("vault") })
  const offR = onRound(info => heard.push(info))
  await Promise.all(roundWork())
  roundDone({ live: true })
  assert.deepEqual(ran, ["vault"])
  assert.deepEqual(heard, [{ live: true }])
  off(); offR()
  await Promise.all(roundWork())
  roundDone({ live: false })
  assert.deepEqual(ran, ["vault"], "gone with the screen")
  assert.equal(heard.length, 1)
})

test("a relay stays open from one poll to the next (V-W4)", () => {
  assert.ok(RELAY_IDLE_MS > POLL_MS, "nostr-tools' default (20 s) closed every socket between two polls")
  assert.equal(pool.idleTimeout, RELAY_IDLE_MS)
})
