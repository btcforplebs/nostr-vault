// DM reads from a relay that refuses REQ until AUTH (a Haven inbox only lets its owner read): the load and the live
// subscription answer the AUTH, signed by the user for that relay only, and the wraps come through. A declined AUTH
// ends the load on time and drops the relay, so its stuck socket isn't reused. All in memory: no network.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import * as nip04 from "nostr-tools/nip04"
import { makeAuthEvent } from "nostr-tools/nip42"
import { SimplePool } from "nostr-tools/pool"
import { rumorFor, wrapFor, loadMessages, getMessages, resetMessages, watchMessages } from "../src/net/dms.js"
import { forgetDeclinedAuth } from "../src/net/dm-read-auth.js"

const A = generateSecretKey(), B = generateSecretKey()
const pk = sk => getPublicKey(sk)
const cryptoOf = sk => ({
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
  decrypt04: async (peer, c) => nip04.decrypt(sk, peer, c),
})
const plain = ev => JSON.parse(JSON.stringify(ev))
const fakeChat = () => { const stored = []; return { stored, query: async () => [], event: async ev => { stored.push(plain(ev)); return { ok: true, message: "" } } } }
const RELAY = "wss://a-haven.example"

// A Haven-like inbox: sends an AUTH challenge on connect, closes every REQ with auth-required until a valid AUTH from
// the owner lands, then serves its wraps. `log` records what it saw.
function havenInbox(owner, wraps, log, { refuseAuth = false, sockets = [] } = {}) {
  let n = 0
  return class FakeRelaySocket {
    static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor(url) {
      this.url = url; this.readyState = 0; this.authed = false; this.challenge = `chal-${++n}`; sockets.push(this); log.push(["OPEN"])
      setTimeout(() => { this.readyState = 1; this.onopen?.(); this.reply(["AUTH", this.challenge]) })
    }
    reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
    send(raw) {
      const [type, a] = JSON.parse(raw)
      if (type === "AUTH") {
        const ok = !refuseAuth && a.kind === 22242 && verifyEvent(a) && a.pubkey === owner && a.tags.some(t => t[0] === "challenge" && t[1] === this.challenge)
        this.authed ||= ok; log.push(["AUTH", ok]); return this.reply(["OK", a.id, ok, ok ? "" : "auth-required: bad auth"])
      }
      if (type === "REQ") {
        log.push(["REQ", this.authed, a])
        if (!this.authed) return this.reply(["CLOSED", a, "auth-required: only the owner may read"])
        for (const w of wraps) this.reply(["EVENT", a, w])
        return this.reply(["EOSE", a])
      }
      if (type === "CLOSE") log.push(["CLOSE", a])
    }
    close() { this.readyState = 3; this.onclose?.({}) }
    /** The network drops: the relay is gone, the page didn't ask. */
    lose() { this.readyState = 3; this.onclose?.({ code: 1006 }) }
  }
}

const session = { method: "nip07", pubkey: pk(A) }
const signerOf = (sk, { decline = false, count } = {}) => ({ signEvent: async t => { if (t.kind === 22242) { if (count) count.n++; if (decline) throw new Error("user declined") } return finalizeEvent(t, sk) } })
const until = async f => { for (let i = 0; i < 100 && !f(); i++) await new Promise(r => setTimeout(r, 20)) }

test("a load reads wraps from an inbox that refuses REQ until AUTH", async () => {
  const wrap = await wrapFor(rumorFor(pk(B), pk(A), "hello from B"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A))
  const log = []
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [wrap], log) })
  resetMessages(pk(A))
  try {
    await loadMessages({ vault: {}, session, signer: signerOf(A) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 500 })
    assert.deepEqual([...getMessages().messages.values()].map(m => m.content), ["hello from B"])
    assert.ok(log.some(e => e[0] === "AUTH" && e[1]), "the owner AUTHed")
    assert.ok(log.some(e => e[0] === "REQ" && e[1]), "and asked again once in")
  } finally { net.destroy() }
})

test("the live subscription answers AUTH too, and new wraps arrive", async () => {
  const wrap = await wrapFor(rumorFor(pk(B), pk(A), "live one"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A))
  const log = []
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [wrap], log) })
  resetMessages(pk(A))
  const close = watchMessages({ vault: {}, session, signer: signerOf(A) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net })
  try {
    for (let i = 0; i < 50 && !getMessages().messages.size; i++) await new Promise(r => setTimeout(r, 20))
    assert.deepEqual([...getMessages().messages.values()].map(m => m.content), ["live one"])
  } finally { close(); net.destroy() }
})

test("one AUTH per connection: three load queries and the live subscription ask the signer once", async () => {
  const log = [], count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], log) })
  const ctx = { vault: {}, session, signer: signerOf(A, { count }) }
  resetMessages(pk(A))
  try {
    await loadMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    const close = watchMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net })
    await until(() => log.filter(e => e[0] === "REQ" && e[1]).length >= 4)
    close()
    assert.equal(count.n, 1)
    assert.equal(log.filter(e => e[0] === "AUTH").length, 1)
  } finally { net.destroy() }
})

test("closing the live subscription closes the REQ re-sent after AUTH", async () => {
  const log = []
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], log) })
  resetMessages(pk(A))
  const close = watchMessages({ vault: {}, session, signer: signerOf(A) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net })
  try {
    await until(() => log.some(e => e[0] === "REQ" && e[1]))
    const resent = log.find(e => e[0] === "REQ" && e[1])[2]
    close()
    await until(() => log.some(e => e[0] === "CLOSE" && e[1] === resent))
    assert.ok(log.some(e => e[0] === "CLOSE" && e[1] === resent), "the relay was told to stop it")
  } finally { net.destroy() }
})

test("a declined AUTH ends the load at once, keeps the socket, and isn't asked again until Refresh", async () => {
  const wrap = await wrapFor(rumorFor(pk(B), pk(A), "after refresh"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A))
  const log = [], count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [wrap], log) })
  const closed = []
  const close = net.close.bind(net)
  net.close = urls => { closed.push(...urls); close(urls) }
  resetMessages(pk(A))
  forgetDeclinedAuth()
  try {
    const t0 = Date.now()
    await loadMessages({ vault: {}, session, signer: signerOf(A, { decline: true, count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 5000 })
    assert.ok(Date.now() - t0 < 3000, "ended without waiting out the timers")
    assert.equal(count.n, 1, "one prompt")
    assert.deepEqual(closed, [], "nothing stuck, so nothing dropped")
    await loadMessages({ vault: {}, session, signer: signerOf(A, { decline: true, count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    assert.equal(count.n, 1, "coming back doesn't prompt again")
    forgetDeclinedAuth() // Refresh / Try again
    await loadMessages({ vault: {}, session, signer: signerOf(A, { count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 500 })
    assert.equal(count.n, 2, "asked once more")
    assert.equal(log.filter(e => e[0] === "OPEN").length, 1, "on the same socket")
    assert.deepEqual([...getMessages().messages.values()].map(m => m.content), ["after refresh"])
  } finally { net.destroy() }
})

test("a signer that never answers counts as declined: the load still ends", async () => {
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], []) })
  resetMessages(pk(A))
  forgetDeclinedAuth()
  const ctx = { vault: {}, session, signer: { signEvent: t => (t.kind === 22242 ? new Promise(() => {}) : finalizeEvent(t, A)) } }
  try {
    const t0 = Date.now()
    await loadMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    assert.ok(Date.now() - t0 < 8000 + 3000, "ended by the AUTH wait, not never")
    assert.equal(getMessages().loaded, true)
  } finally { net.destroy(); forgetDeclinedAuth() }
})

test("after the connection drops and comes back with a new challenge, the inbox is AUTHed again: live and on the next load", async () => {
  const wraps = []
  const log = [], sockets = [], count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), wraps, log, { sockets }), enableReconnect: true })
  const ctx = { vault: {}, session, signer: signerOf(A, { count }) }
  resetMessages(pk(A))
  forgetDeclinedAuth()
  const close = watchMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net })
  try {
    await until(() => log.some(e => e[0] === "REQ" && e[1]))
    const relay = await net.ensureRelay(RELAY)
    relay.resubscribeBackoff = [20]
    wraps.push(await wrapFor(rumorFor(pk(B), pk(A), "after the blip"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A)))
    sockets[0].lose()
    await until(() => getMessages().messages.size > 0)
    assert.deepEqual([...getMessages().messages.values()].map(m => m.content), ["after the blip"], "the live subscription came back")
    assert.equal(count.n, 2, "a second AUTH, for the new challenge")
    wraps.push(await wrapFor(rumorFor(pk(B), pk(A), "on refresh"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A)))
    await loadMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 500 })
    assert.ok([...getMessages().messages.values()].some(m => m.content === "on refresh"), "and a load on the new socket reads too")
    assert.equal(count.n, 2, "without asking again")
  } finally { close(); net.destroy() }
})

test("an inbox that refuses the AUTH is dropped, so the next look starts a fresh socket", async () => {
  const log = []
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], log, { refuseAuth: true }) })
  const closed = []
  const close = net.close.bind(net)
  net.close = urls => { closed.push(...urls); close(urls) }
  resetMessages(pk(A))
  forgetDeclinedAuth()
  try {
    await loadMessages({ vault: {}, session, signer: signerOf(A) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    assert.ok(closed.map(u => u.replace(/\/$/, "")).includes(RELAY))
    assert.equal(getMessages().loaded, true)
  } finally { net.destroy() }
})

// Tron, #879: a relay that hands out a new challenge with every "auth-required" (and never lets the reader in).
// nostr-tools sends only a connection's first AUTH, so further ones can't help: one AUTH per connection, then stop.
function rotatingRelay(log) {
  let n = 0
  return class RotatingSocket {
    static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor(url) { this.url = url; this.readyState = 0; setTimeout(() => { this.readyState = 1; this.onopen?.(); this.reply(["AUTH", `rot-${++n}`]) }) }
    reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
    send(raw) {
      const [type, a] = JSON.parse(raw)
      if (type === "AUTH") { log.auth++; return this.reply(["OK", a.id, true, ""]) }
      if (type === "REQ") { log.req++; this.reply(["AUTH", `rot-${++n}`]); return this.reply(["CLOSED", a, "auth-required: again"]) }
    }
    close() { this.readyState = 3; this.onclose?.({}) }
  }
}

test("a relay that rotates its challenge on every refusal gets one AUTH per connection, not a loop", async () => {
  const log = { auth: 0, req: 0 }, count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: rotatingRelay(log) })
  const ctx = { vault: {}, session, signer: signerOf(A, { count }) }
  resetMessages(pk(A))
  try {
    const t0 = Date.now()
    await loadMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    assert.ok(Date.now() - t0 < 3000, "the load ends on its own, not by the overall timer")
    const close = watchMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net })
    await new Promise(r => setTimeout(r, 500))
    close()
    assert.equal(count.n, 1, "the signer was asked once")
    assert.equal(log.auth, 1)
    assert.ok(log.req <= 8, `REQs stay bounded (3 queries + 1 watch, each at most twice): ${log.req}`)
  } finally { net.destroy() }
})

test("a connection AUTHed as one account is dropped, not reused, when another account reads", async () => {
  const log = []
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], log) })
  const closed = []
  const close = net.close.bind(net)
  net.close = urls => { closed.push(...urls); close(urls) }
  resetMessages(pk(A))
  try {
    await loadMessages({ vault: {}, session, signer: signerOf(A) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    assert.deepEqual(closed, [])
    // Signed out and in as B without a reload: B's REQ is refused on A's connection, which can't AUTH again.
    const sessionB = { method: "nip07", pubkey: pk(B) }
    await loadMessages({ vault: {}, session: sessionB, signer: signerOf(B) }, [RELAY], { crypto: cryptoOf(B), chat: fakeChat(), net, wait: 300 })
    assert.ok(closed.length > 0, "A's connection was dropped")
  } finally { net.destroy() }
})

// Tron's #879 follow-ups: what the screen is told, the live subscription coming back after a drop, and no stall on a
// relay that never sends a challenge.
const { getAuthProblems, onAuthProblems } = await import("../src/net/dm-read-auth.js")

test("a declined AUTH is on the screen until Refresh", async () => {
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], []) })
  resetMessages(pk(A))
  let told = 0
  const off = onAuthProblems(() => told++)
  try {
    await loadMessages({ vault: {}, session, signer: signerOf(A, { decline: true }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    assert.deepEqual(getAuthProblems().map(p => [p.url.replace(/\/$/, ""), p.kind]), [[RELAY, "declined"]])
    assert.ok(told >= 1, "the screen was told")
    forgetDeclinedAuth()
    assert.deepEqual(getAuthProblems(), [])
  } finally { off(); net.destroy() }
})

test("a refused AUTH: the live subscription tries a fresh look once more, then stops and says so", async () => {
  const log = [], count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], log, { refuseAuth: true }) })
  resetMessages(pk(A))
  const close = watchMessages({ vault: {}, session, signer: signerOf(A, { count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, retry: [20] })
  try {
    await until(() => getAuthProblems().length > 0)
    await new Promise(r => setTimeout(r, 300))
    assert.deepEqual(getAuthProblems().map(p => p.kind), ["refused"])
    assert.ok(count.n <= 2, `at most two signatures: ${count.n}`)
    const reqs = log.filter(e => e[0] === "REQ").length
    await new Promise(r => setTimeout(r, 300))
    assert.equal(log.filter(e => e[0] === "REQ").length, reqs, "and then it stops asking")
  } finally { close(); net.destroy(); forgetDeclinedAuth() }
})

test("when a read drops the inbox's connection, the live subscription comes back on a fresh one", async () => {
  const wraps = [], log = [], count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), wraps, log) })
  const ctx = { vault: {}, session, signer: signerOf(A, { count }) }
  resetMessages(pk(A))
  const close = watchMessages(ctx, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, retry: [20] })
  try {
    await until(() => log.some(e => e[0] === "REQ" && e[1]))
    wraps.push(await wrapFor(rumorFor(pk(B), pk(A), "after the drop"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A)))
    net.close([RELAY]) // what a read does when an AUTH fails on that connection
    await until(() => getMessages().messages.size > 0)
    assert.deepEqual([...getMessages().messages.values()].map(m => m.content), ["after the drop"])
    assert.equal(log.filter(e => e[0] === "OPEN").length, 2, "a fresh connection")
    assert.equal(count.n, 2, "AUTHed again on it")
  } finally { close(); net.destroy() }
})

test("a relay that says auth-required but never sends a challenge doesn't stall the load", async () => {
  class Silent {
    static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor() { this.readyState = 0; setTimeout(() => { this.readyState = 1; this.onopen?.() }) }
    send(raw) { const [type, a] = JSON.parse(raw); if (type === "REQ") setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(["CLOSED", a, "auth-required: no"]) })) }
    close() { this.readyState = 3; this.onclose?.({}) }
  }
  const net = new SimplePool({ websocketImplementation: Silent })
  const count = { n: 0 }
  resetMessages(pk(A))
  try {
    const t0 = Date.now()
    await loadMessages({ vault: {}, session, signer: signerOf(A, { count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 5000 })
    assert.ok(Date.now() - t0 < 700, `ended in ${Date.now() - t0} ms`)
    assert.equal(count.n, 0, "nothing to sign without a challenge")
    const t1 = Date.now()
    await loadMessages({ vault: {}, session, signer: signerOf(A, { count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 5000 })
    assert.ok(Date.now() - t1 < 150, `the same connection doesn't wait again: ${Date.now() - t1} ms`)
  } finally { net.destroy(); forgetDeclinedAuth() }
})

test("a forged copy of a wrap sent first does not hide the real one", async () => {
  const wrap = await wrapFor(rumorFor(pk(B), pk(A), "the real message"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A))
  const forged = { ...plain(wrap), sig: "0".repeat(128) } // the real id, a signature that fails
  const log = []
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [forged, wrap], log) })
  resetMessages(pk(A))
  try {
    await loadMessages({ vault: {}, session, signer: signerOf(A) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 500 })
    assert.deepEqual([...getMessages().messages.values()].map(m => m.content), ["the real message"])
  } finally { net.destroy() }
})

// A bunker account (NIP-46) is never asked to sign by itself (Logen, df3ddfa2): the relay is marked as asking to sign
// in, and the Relays page's `Sign in now` signs in once and re-sends the held reads.
const bunker = { method: "nip46", pubkey: pk(A) }
const ownInbox = () => finalizeEvent({ kind: 10050, created_at: Math.floor(Date.now() / 1000), tags: [["relay", RELAY]], content: "" }, A)

test("a bunker account's load never signs by itself: it ends at once, the relay asks to sign in", async () => {
  const { getRelayStatus, resetRelayStatus } = await import("../src/net/relay-status.js")
  const { getAuthProblems } = await import("../src/net/dm-read-auth.js")
  resetRelayStatus(); forgetDeclinedAuth()
  const log = [], count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], log) })
  resetMessages(pk(A))
  try {
    const t0 = Date.now()
    await loadMessages({ vault: {}, session: bunker, signer: signerOf(A, { count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 500 })
    assert.ok(Date.now() - t0 < 3000, "the load doesn't wait out a bunker's sign-in time")
    assert.equal(count.n, 0, "the bunker was never asked")
    assert.equal(log.filter(e => e[0] === "AUTH").length, 0)
    assert.equal(getRelayStatus(RELAY).signIn, "asked")
    assert.deepEqual(getAuthProblems(), [{ url: RELAY + "/", kind: "held" }])
  } finally { net.destroy(); forgetDeclinedAuth() }
})

test("a bunker's live read waits for Sign in now: one tap signs in once and the wraps come through", async () => {
  const { setRelayAuth, sawEvent, resetRelayAuth, canSignInNow, signInNow } = await import("../src/net/relay-auth.js")
  const { resetRelayStatus } = await import("../src/net/relay-status.js")
  const { onResyncNeeded } = await import("../src/net/dms.js")
  resetRelayStatus(); forgetDeclinedAuth(); resetRelayAuth()
  const wrap = await wrapFor(rumorFor(pk(B), pk(A), "after the tap"), { signer: signerOf(B), crypto: cryptoOf(B), me: pk(B) }, pk(A))
  const log = [], count = { n: 0 }
  const signer = signerOf(A, { count })
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [wrap], log) })
  setRelayAuth({ session: bunker, signer }); sawEvent(ownInbox())
  resetMessages(pk(A))
  const resyncs = []
  const off = onResyncNeeded(urls => resyncs.push(urls))
  const close = watchMessages({ vault: {}, session: bunker, signer }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net })
  try {
    await until(() => log.some(e => e[0] === "REQ"))
    await new Promise(r => setTimeout(r, 300))
    assert.equal(count.n, 0, "nothing signed before the tap")
    assert.equal(getMessages().messages.size, 0)
    assert.ok(canSignInNow(RELAY), "the Relays page offers Sign in now")
    assert.equal(await signInNow(RELAY, net), true)
    await until(() => getMessages().messages.size > 0)
    assert.deepEqual([...getMessages().messages.values()].map(m => m.content), ["after the tap"])
    assert.equal(count.n, 1, "one tap, one signature")
    assert.equal(log.filter(e => e[0] === "AUTH").length, 1)
    assert.deepEqual(resyncs, [[RELAY + "/"]], "the screens look again once")
  } finally { close(); off(); net.destroy(); resetRelayAuth(); forgetDeclinedAuth() }
})

test("a key in the browser still signs the DM read by itself", async () => {
  const log = [], count = { n: 0 }
  const net = new SimplePool({ websocketImplementation: havenInbox(pk(A), [], log) })
  resetMessages(pk(A)); forgetDeclinedAuth()
  try {
    await loadMessages({ vault: {}, session: { method: "local", pubkey: pk(A) }, signer: signerOf(A, { count }) }, [RELAY], { crypto: cryptoOf(A), chat: fakeChat(), net, wait: 300 })
    assert.equal(count.n, 1)
  } finally { net.destroy() }
})
