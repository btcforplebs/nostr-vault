// Messages that arrive live open by themselves (net/dm-live.js): a burst with a key in small batches, through a bunker
// one at a time and slower after 40, and a signer that refuses or is silent isn't asked on. Throwaway keys, no network.
import "./support/no-network.mjs"
import test, { after, afterEach } from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { pool } from "../src/net/pool.js"
import { LIVE_BUNKER } from "../src/net/dm-live.js"
import { fitsBunker } from "../src/net/bunker-size.js"
import { loadOlder } from "../src/net/dm-older.js"
import { OPEN_BATCH, OPEN_LIMIT, TROUBLE_REFUSED, TROUBLE_UNREACHABLE, getMessages, loadMessages, onMessages, openMore, resetMessages, rumorFor, watchMessages, wrapFor } from "../src/net/dms.js"
import { WRONG_ACCOUNT } from "../src/signer/nip07.js"
after(() => pool.destroy())

const A = generateSecretKey(), B = generateSecretKey(), ME = getPublicKey(A), key = (sk, pk) => nip44.getConversationKey(sk, pk)
const envB = { signer: { signEvent: async t => finalizeEvent(t, B) }, crypto: { encrypt: async (p, t) => nip44.encrypt(t, key(B, p)) }, me: getPublicKey(B) }
const wraps = (n, name = "m") => Promise.all(Array.from({ length: n }, (_, i) => wrapFor(rumorFor(getPublicKey(B), ME, name + i, 1000 + i), envB, ME)))
const broken = (i, size = 80) => finalizeEvent({ kind: 1059, created_at: 1000 + i, tags: [["p", ME]], content: "broken" + i + "A".repeat(size) }, generateSecretKey())
const tick = (ms = 0) => new Promise(r => setTimeout(r, ms))
/** Waits for what comes next instead of a fixed time, which a busy machine can miss. */
const until = async ok => { for (const end = Date.now() + 20_000; !ok() && Date.now() < end;) await tick(5) }

// Also after a test that failed: its page stops, and what was still opening ends, before the next one starts.
const pages = []
afterEach(async () => {
  const ended = pages.splice(0)
  for (const s of ended) s.off()
  resetMessages("e".repeat(64))
  await Promise.allSettled(ended.flatMap(s => s.pushed))
})

/** A page listening. `s.fail`: what the signer throws; s.t the clock; s.later the pending timer. */
function page(method) {
  resetMessages(ME)
  const s = { asks: 0, atOnce: 0, most: 0, fail: null, max: Infinity, t: 1e6, later: null, draws: [], seen: 0, pushed: [] }; pages.push(s)
  const crypto = { decrypt: async (p, c) => {
    const n = ++s.asks; s.most = Math.max(s.most, ++s.atOnce)
    try { await tick(); const planned = s.plan?.(n); if (planned) throw planned; if (s.fails > 0) { s.fails--; throw new Error("hiccup") } if (s.fail) throw s.fail; if (c.length > s.max) throw silent(); return nip44.decrypt(c, key(A, p)) } finally { s.atOnce-- }
  } }
  s.ctx = { vault: {}, session: { method, pubkey: ME }, signer: {} }
  s.opts = { crypto, chat: { event: async () => ({ ok: true }), query: async () => [] } }
  watchMessages(s.ctx, ["wss://r"], { ...s.opts, clock: () => s.t, later: (f, ms) => { s.later = { f, ms }; return () => { s.later = null } }, subscribe: (r, f, o) => { s.push = ev => { const p = o.onevent(ev); s.pushed.push(p); return p }; return { close() {} } } })
  s.off = onMessages(() => { const n = getMessages().messages.size; if (n !== s.seen) { s.draws.push(n - s.seen); s.seen = n } })
  s.fire = async () => { const l = s.later; s.later = null; s.t += l.ms; l.f(); await until(() => s.later || !getMessages().more) }
  return s
}
const open = () => getMessages().messages.size, names = () => [...getMessages().messages.values()].map(m => m.content)

test("a key or an extension: a burst of 100 opens by itself, a few at a time", async () => {
  for (const method of ["local", "nip07"]) {
    const s = page(method)
    await Promise.all((await wraps(100)).map(w => s.push(w)))
    assert.equal(open(), 100); assert.equal(getMessages().more, 0)
    assert.ok(Math.max(...s.draws) <= OPEN_BATCH, "small batches"); s.off()
  }
})

test("a bunker: one at a time and in order, 40 straight, then 6 a minute, newest first, with Open more meanwhile", async () => {
  const s = page("nip46"), all = await wraps(60)
  await Promise.all(all.map(w => s.push(w)))
  assert.equal(s.most, 1, "never two requests at once")
  assert.equal(open(), LIVE_BUNKER.straight); assert.equal(getMessages().more, 20)
  assert.deepEqual(names().slice(0, 3), ["m0", "m1", "m2"]); assert.equal(getMessages().trouble, "")
  await s.fire(); assert.equal(s.later.ms, 10_000); assert.equal(open(), 41); assert.equal(names().at(-1), "m59")
  for (let i = 0; i < 6; i++) await s.fire()
  assert.equal(open(), 47, "a minute later six more")
  await openMore(s.ctx, s.opts); assert.equal(open(), 60); assert.equal(getMessages().more, 0)
  // A trickle never earns more than 6 a minute either.
  s.t += 60_000; await s.fire()
  const [a, b] = await wraps(2, "x"); await s.push(a); assert.equal(open(), 61); await s.push(b); assert.equal(open(), 62); s.off()
})

const silent = () => Object.assign(new Error("silent"), { unreachable: true })

test("a signer that is gone is asked nothing more; the rest wait with the reason, and go on after Open more", async () => {
  const s = page("nip46"), all = await wraps(50)
  s.fail = silent()
  await Promise.all(all.map(w => s.push(w)))
  assert.equal(s.asks, 2, "one message, and one line of ours to be sure"); assert.equal(getMessages().more, 50); assert.equal(getMessages().trouble, TROUBLE_UNREACHABLE)
  await s.push((await wraps(1, "late"))[0]); assert.equal(s.asks, 2, "a new one doesn't ask either"); assert.equal(getMessages().more, 51)
  await openMore(s.ctx, s.opts); assert.equal(getMessages().more, 51, "still silent: nothing is dropped"); assert.equal(getMessages().trouble, TROUBLE_UNREACHABLE)
  s.fail = null
  await openMore(s.ctx, s.opts); await until(() => open() === 51)
  assert.equal(open(), 51, "40 by the button, the others by themselves"); assert.equal(getMessages().trouble, ""); assert.equal(getMessages().more, 0); s.off()
})

test("a signer that refuses: two messages and one line of ours, then nothing more", async () => {
  for (const [method, asks] of [["nip46", 3], ["nip07", 1 + OPEN_BATCH + 1]]) { // an extension: the first alone, then a batch
    const s = page(method); s.fail = new Error("no")
    await Promise.all((await wraps(20)).map(w => s.push(w)))
    assert.equal(s.asks, asks); assert.equal(getMessages().more, 20); assert.match(getMessages().trouble, /Your signer didn't open/); s.off()
  }
})

test("broken wraps, sent in pairs over and over, never stop the real ones, and leave no notice behind", async () => {
  for (const method of ["nip46", "nip07", "local"]) {
    const s = page(method)
    for (let r = 0; r < 5; r++) {
      await s.push(broken(2 * r)); await s.push(broken(2 * r + 1))
      for (const w of await wraps(3, `r${r}-`)) await s.push(w)
      assert.equal(open(), 3 * (r + 1), `${method}, round ${r}`)
    }
    assert.equal(getMessages().more, 0); assert.equal(getMessages().trouble, ""); s.off()
  }
  // A lone one among real ones waits behind the button, with the reason, and doesn't stop them.
  const s = page("nip07"); await s.push(broken(1)); for (const w of await wraps(3)) await s.push(w)
  assert.equal(open(), 3); assert.equal(getMessages().more, 1); assert.equal(getMessages().trouble, TROUBLE_REFUSED(1)); s.off()
})

test("a signer that fails for a moment loses nothing: what it refused is asked about once more before it counts as broken", async () => {
  for (const [method, fails] of [["nip07", 7], ["nip46", 2]]) {
    const s = page(method), all = await wraps(8)
    await s.push(all[0]); s.fails = fails
    await Promise.all(all.slice(1).map(w => s.push(w)))
    assert.equal(open(), 8, method); assert.equal(getMessages().more, 0); assert.equal(getMessages().trouble, ""); s.off()
  }
})

test("a signer that goes away while it is asked once more: those messages wait, and open when it is back", async () => {
  const wrong = Object.assign(new Error("other"), { wrongAccount: true })
  // An extension: the first alone, seven, our line, then the same again; one is refused twice before the account changes.
  const s = page("nip07"), all = await wraps(8)
  await s.push(all[0]); const from = s.asks
  s.plan = n => (n <= from + 7 ? new Error("no") : n === from + 8 ? null : n === from + 9 ? new Error("no") : wrong)
  await Promise.all(all.slice(1).map(w => s.push(w)))
  assert.equal(open(), 1); assert.equal(getMessages().more, 7, "none is dropped"); assert.equal(getMessages().trouble, WRONG_ACCOUNT)
  s.plan = null; await openMore(s.ctx, s.opts); await until(() => open() === 8)
  assert.equal(open(), 8); assert.equal(getMessages().trouble, ""); s.off()
})

test("a wrap too big for a bunker's relay is never asked about; the others open, live and from a load", async () => {
  assert.equal(fitsBunker(broken(1, 40_000)), true); assert.equal(fitsBunker(broken(1, 50_000)), false)
  const big = Array.from({ length: 8 }, (_, i) => broken(9e8 + i, 50_000)), real = await wraps(3)
  const s = page("nip46")
  for (const w of [...big, ...real]) await s.push(w)
  assert.equal(open(), 3); assert.equal(getMessages().tooBig, 8, "counted, for the line that says so"); assert.equal(s.asks, 6); assert.equal(getMessages().more, 0); assert.equal(getMessages().trouble, ""); s.off()
  const again = page("nip46")
  await loadMessages(again.ctx, [], { ...again.opts, cache: false, chat: { ...again.opts.chat, query: async () => [...big, ...real] } })
  assert.equal(open(), 3); assert.equal(getMessages().tooBig, 8); assert.equal(getMessages().trouble, ""); again.off()
  const ext = page("nip07"); await ext.push(big[0]); assert.equal(ext.asks, 1, "an extension has no such limit"); assert.equal(getMessages().tooBig, 0); ext.off()
})

test("a request a stricter relay turns down doesn't stop live opening, nor hold up the inbox", async () => {
  const mid = Array.from({ length: 8 }, (_, i) => broken(9e8 + i, 20_000)), real = await wraps(6)
  const s = page("nip46"); s.max = 15_000
  await s.push(mid[0]); for (const w of real.slice(0, 3)) await s.push(w)
  assert.equal(open(), 3); assert.equal(getMessages().more, 1); assert.equal(getMessages().trouble, TROUBLE_REFUSED(1))
  const load = { ...s.opts, cache: false, chat: { ...s.opts.chat, query: async () => [...mid, ...real] } }
  await loadMessages(s.ctx, [], load); await openMore(s.ctx, s.opts)
  assert.equal(open(), 6, "eight in front hold up one look at most"); s.off()
})

test("the first load keeps its limit: what it left waiting isn't opened by the live subscription sending it again", async () => {
  const s = page("nip46"), all = await wraps(OPEN_LIMIT.nip46 + 5)
  await loadMessages(s.ctx, [], { ...s.opts, cache: false, chat: { ...s.opts.chat, query: async () => all } })
  assert.equal(getMessages().more, 5)
  await Promise.all(all.map(w => s.push(w)))
  assert.equal(open(), OPEN_LIMIT.nip46); assert.equal(getMessages().more, 5); s.off()
})

test("what a load's signer refused waits behind Open more, and opens from there", async () => {
  const s = page("nip07"), all = await wraps(20)
  s.fail = new Error("no")
  await loadMessages(s.ctx, [], { ...s.opts, cache: false, chat: { ...s.opts.chat, query: async () => all } })
  assert.equal(getMessages().more, 20); assert.equal(getMessages().trouble, TROUBLE_REFUSED(20))
  s.fail = null; await openMore(s.ctx, s.opts)
  assert.equal(open(), 20); assert.equal(getMessages().more, 0); assert.equal(getMessages().trouble, ""); s.off()
})

test("reading older messages never asks a signer that stopped, nor again for what it refused; a tap does", async () => {
  const s = page("nip07"), all = await wraps(6), older = o => loadOlder(s.ctx, [], { ...s.opts, ...o })
  s.fail = new Error("no")
  for (const w of all.slice(0, 5)) await s.push(w)
  const stopped = s.asks
  for (let i = 0; i < 3; i++) await older()
  assert.equal(s.asks, stopped); assert.equal(getMessages().more, 5)
  s.fail = null; await older({ retry: true }); assert.equal(open(), 5); assert.equal(getMessages().more, 0)
  // One broken wrap waiting: older ones are still read, and it isn't asked about by itself again.
  await s.push(broken(1)); const asks = s.asks; await older(); assert.equal(s.asks, asks); assert.equal(getMessages().more, 1); s.off()
})

test("another account: nothing of the first one's goes on opening", async () => {
  const s = page("nip46")
  const p = Promise.all((await wraps(20)).map(w => s.push(w)))
  await tick(5); resetMessages("f".repeat(64)); await p; await tick(30)
  assert.equal(open(), 0); assert.ok(s.asks < 10); assert.equal(getMessages().more, 0); s.off()
})
