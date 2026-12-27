// A relay that didn't answer to the end hasn't been read (Tron's check of #4395): what it left out is asked for by the next
// look and as someone scrolls up, and until then nothing says the chat starts here. Real sockets' behaviour, no network.
import "./support/no-network.mjs"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { LivePool, pool } from "../src/net/pool.js"
import { dmStops, getMessages, loadMessages, resetMessages, rumorFor, wrapFor } from "../src/net/dms.js"
import { forgetOlder, loadOlder, olderState } from "../src/net/dm-older.js"
import { queryWithAuth } from "../src/net/dm-read-auth.js"
after(() => pool.destroy())

const A = generateSecretKey(), B = generateSecretKey(), ME = getPublicKey(A), THEM = getPublicKey(B), key = (sk, pk) => nip44.getConversationKey(sk, pk), DAY = 86400
const envB = { signer: { signEvent: async t => finalizeEvent(t, B) }, crypto: { encrypt: async (p, t) => nip44.encrypt(t, key(B, p)) }, me: THEM }
const wraps = (n, name, at) => Promise.all(Array.from({ length: n }, async (_, i) => ({ ...await wrapFor(rumorFor(THEM, ME, name + i, 1000 + i), envB, ME), created_at: at(i) })))
const crypto = { decrypt: async (p, c) => nip44.decrypt(c, key(A, p)) }, chat = { event: async () => ({ ok: true }), query: async () => [] }
const R = "wss://r.example"
// The relay: `answer(filter)` -> true to answer, "part" for events without an EOSE, a text to close the ask with, false for silence; "down" refuses to open.
let answer = () => true, stored = []
class Sock { static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
  constructor(url) { this.url = url; this.readyState = 0; setTimeout(() => { if (answer === "down") { this.readyState = 3; this.onerror?.({}); this.onclose?.({}); return } this.readyState = 1; this.onopen?.() }) }
  send(raw) { const [t, id, f] = JSON.parse(raw), how = t === "REQ" && answer(f); if (!how) return
    if (typeof how === "string" && how !== "part") return setTimeout(() => this.onmessage?.({ data: JSON.stringify(["CLOSED", id, how]) }))
    setTimeout(() => { for (const e of stored.filter(e => f.kinds.includes(e.kind) && !f.authors && e.created_at >= (f.since ?? 0) && e.created_at <= (f.until ?? Infinity)).sort((a, b) => b.created_at - a.created_at).slice(0, how === "part" ? 10 : 50)) this.onmessage?.({ data: JSON.stringify(["EVENT", id, e]) })
      if (how === true) this.onmessage?.({ data: JSON.stringify(["EOSE", id]) }) }) }
  close() { if (this.readyState >= 2) return; this.readyState = 3; setTimeout(() => this.onclose?.({})) } }
const count = p => [...getMessages().messages.values()].filter(m => m.content.startsWith(p)).length
function browser() {
  resetMessages(ME); forgetOlder(); answer = () => true; stored = []
  const pools = () => new LivePool({ websocketImplementation: Sock, verifyEvent: () => true }), ctx = { vault: {}, session: { method: "local", pubkey: ME }, signer: {} }, s = { t: Date.now(), net: pools(), rested() { s.net.destroy(); s.net = pools() } } // a relay that didn't connect is left alone for a minute
  s.load = o => loadMessages(ctx, [R], { net: s.net, crypto, chat, cache: false, wait: 250, clock: () => s.t, ...o })
  s.older = o => loadOlder(ctx, [R], { net: s.net, crypto, chat, ...o })
  return s
}
let base = Math.floor(Date.now() / 1000)

test("a read says whether the relay answered to the end", async () => {
  const s = browser(); stored = await wraps(20, "m", i => base - i)
  const ask = () => queryWithAuth(s.net, [R], { kinds: [1059] }, { maxWait: 150, authWait: 50 })
  const whole = await ask(); assert.equal(whole.length, 20); assert.equal(whole.short, undefined)
  answer = () => "part"; const part = await ask(); assert.equal(part.length, 10); assert.equal(part.short, true)
  answer = () => false; assert.equal((await ask()).short, true); s.net.destroy()
})

for (const bad of ["silent", "down"]) test(`a relay ${bad} on the first look: named, never "Start of this chat", and read by the next look`, async () => {
  const s = browser(); stored = await wraps(20, "old", i => base - 30 * DAY + i)
  answer = bad === "down" ? "down" : () => false
  await s.load(); assert.equal(getMessages().loaded, true); assert.equal(dmStops(R), null)
  assert.equal(olderState(ME).done, false)
  await s.older({ page: async () => ({ evs: [], ok: false }) }); assert.deepEqual(olderState(ME).failed, [R])
  answer = () => true; s.t += 6 * 60_000; s.rested()
  await s.load(); assert.equal(count("old"), 20); s.net.destroy()
  const again = browser(); answer = bad === "down" ? "down" : () => false; stored = await wraps(20, "old", i => base - 30 * DAY + i)
  await again.load(); answer = () => true; again.rested(); await again.older(); assert.equal(count("old"), 20, "scrolling up brings them too"); assert.equal(olderState(ME).done, true); again.net.destroy()
})

for (const how of ["the next look", "scrolling up"]) test(`asleep 10 days and the second page doesn't come: ${how} fills the gap`, async () => {
  const s = browser(); stored = await wraps(1, "first", () => base - 10)
  await s.load(); await s.older(); assert.equal(olderState(ME).done, true)
  stored.push(...await wraps(80, "early", i => base + 3 * DAY + i), ...await wraps(60, "late", i => base + 9 * DAY + i))
  s.t += 10 * DAY * 1000; answer = f => !f.until
  await s.load(); assert.equal(count("late"), 50); assert.equal(count("early"), 0); assert.equal(olderState(ME).done, false, "not the start of the chat")
  answer = () => true
  if (how === "the next look") { s.t += 6 * 60_000; await s.load() } else await s.older()
  assert.equal(count("late"), 60); assert.equal(count("early"), 80); assert.equal(olderState(ME).done, true); s.net.destroy()
})

test("a page reloaded after 10 days away, its second page cut: the next look fills the gap", async () => {
  const s = browser(), first = await wraps(1, "first", () => base - 10 * DAY)
  stored = [...first, ...await wraps(80, "early", i => base - 7 * DAY + i), ...await wraps(60, "late", i => base - 3600 + i)]
  const had = { chat: { ...chat, query: async () => first } }
  answer = f => !f.until; await s.load(had); assert.equal(count("late"), 50); assert.equal(count("early"), 0); assert.equal(olderState(ME).done, false)
  answer = () => true; s.t += 6 * 60_000; await s.load(had)
  assert.equal(count("late"), 60); assert.equal(count("early"), 80); assert.ok(dmStops(R)); s.net.destroy()
})

test("a relay that won't serve legacy messages has answered; one that wants a sign-in, or won't serve the wraps, hasn't", async () => {
  for (const why of ["blocked: kind 4 not served here", "restricted: no", "unsupported: kind 4"]) {
    const s = browser(); stored = await wraps(40, "m", i => base - i * 3600)
    answer = f => (f.kinds.includes(4) ? why : true)
    await s.load(); assert.deepEqual([...dmStops(R)].slice(1), [null, null], why)
    const asked = []; answer = f => { asked.push(f); return f.kinds.includes(4) ? why : true }
    s.t += 6 * 60_000; await s.load(); assert.ok(asked.length && asked.every(f => f.since > base - 3 * DAY), "only what is new is asked for")
    await s.older(); assert.deepEqual(olderState(ME).failed, []); assert.equal(olderState(ME).done, true)
    const fresh = browser(); stored = await wraps(5, "m", i => base - i); answer = f => (f.kinds.includes(4) ? why : true)
    await fresh.older(); assert.deepEqual(olderState(ME).failed, [], "scrolled up before any look"); s.net.destroy(); fresh.net.destroy()
  }
  for (const no of [f => (f.kinds.includes(4) ? "error: busy" : true), f => (f.kinds.includes(4) ? "auth-required: no" : true), f => (f.kinds.includes(4) ? true : "blocked: no")]) {
    const s = browser(); answer = no; await s.load(); assert.equal(dmStops(R), null); s.net.destroy()
  }
})
