// An account switch must not leave a group relay signed in (NIP-42) as the account before: NIP-42 has no sign-out, so
// the pool closes every socket signed in, or signing in, as the old account (pool.js dropSignedIn), and no AUTH signed
// by any other key than the account signed in now goes out on any path (pool.js watch: r.auth). All in memory.
import test, { after, afterEach, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import { normalizeURL } from "nostr-tools/utils"
import { LivePool, pool } from "../src/net/pool.js"
import { setRelayAuth, setGroupRelays, resetRelayAuth } from "../src/net/relay-auth.js"
import { resetRelayStatus } from "../src/net/relay-status.js"
import { wrap } from "../src/signer/nip46.js"

after(() => pool.destroy())
const check = (name, fn) => test(name, { timeout: 5000 }, fn)

const A = generateSecretKey(), B = generateSecretKey()
const pkA = getPublicKey(A), pkB = getPublicKey(B)
const GROUP = "wss://groups.example"
const KEY = normalizeURL(GROUP) // the pool's key for it

// A NIP-29 relay as pyramid runs it: a challenge on connect; every REQ and EVENT refused with auth-required until an
// AUTH lands; from then on the socket is that key's, and an EVENT by anyone else is refused (pyramid's words). `log`
// records each AUTH as ["AUTH", socket number, pubkey] and every refusal.
function groupRelay(log) {
  let n = 0
  return class FakeSocket {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor(url) {
      this.url = url; this.readyState = 0; this.n = ++n; this.as = null; this.challenge = `chal-${this.n}`
      setTimeout(() => { this.readyState = 1; this.onopen?.(); this.reply(["AUTH", this.challenge]) })
    }
    reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
    send(raw) {
      const [type, a] = JSON.parse(raw)
      if (type === "AUTH") {
        const ok = !this.as && a.kind === 22242 && verifyEvent(a) && a.tags.some(t => t[0] === "challenge" && t[1] === this.challenge)
        if (ok) this.as = a.pubkey
        log.push(["AUTH", this.n, a.pubkey])
        return this.reply(["OK", a.id, ok, ok ? "" : "auth-required: bad auth"])
      }
      if (type === "REQ") {
        // A bunker's replies (kind 24133) are open to anyone, as on the usual bunker relays.
        if (JSON.parse(raw).slice(2).some(f => f.kinds?.includes(24133))) { log.push(["SIGNER-REQ", this.n]); return this.reply(["EOSE", a]) }
        if (!this.as) return this.reply(["CLOSED", a, "auth-required: sign in first"])
        log.push(["REQ", this.n, this.as])
        return this.reply(["EOSE", a])
      }
      if (type === "EVENT") {
        if (!this.as) return this.reply(["OK", a.id, false, "auth-required: sign in first"])
        if (a.pubkey !== this.as) { log.push(["MISMATCH", this.n, this.as, a.pubkey]); return this.reply(["OK", a.id, false, "restricted: auth and event pubkey mismatch"]) }
        return this.reply(["OK", a.id, true, ""])
      }
    }
    close() { this.readyState = 3; this.onclose?.({}) }
  }
}

const signerOf = (sk, delay = 0) => ({ signEvent: async t => { if (delay) await new Promise(r => setTimeout(r, delay)); return finalizeEvent(t, sk) } })
const signInAs = (sk, delay) => {
  const pk = getPublicKey(sk)
  setRelayAuth({ session: { method: "nip07", pubkey: pk }, signer: signerOf(sk, delay) })
  setGroupRelays(pk, [GROUP]) // groups.js: the account's 10009 names this relay
}
const until = async f => { for (let i = 0; i < 150 && !f(); i++) await new Promise(r => setTimeout(r, 20)) }
const read = relay => new Promise(resolve => {
  const sub = relay.subscribe([{ kinds: [39000], limit: 1 }], { oneose: () => { resolve("eose"); sub.close() }, onclose: reason => resolve(reason) })
})
const message = sk => finalizeEvent({ kind: 9, created_at: Math.floor(Date.now() / 1000), tags: [["h", "g1"]], content: "hi" }, sk)
const auths = log => log.filter(e => e[0] === "AUTH")

let p
beforeEach(() => { resetRelayAuth(); resetRelayStatus() })
afterEach(() => { p?.destroy(); p = null; resetRelayAuth() })

check("after a switch the group relay signs in again as the new account; the old account's socket is gone", async () => {
  const log = []
  p = new LivePool({ websocketImplementation: groupRelay(log) })
  signInAs(A)
  const first = await p.ensureRelay(GROUP)
  assert.equal(await read(first), "eose")
  assert.deepEqual(auths(log), [["AUTH", 1, pkA]])

  signInAs(B)
  assert.equal(first.connected, false, "the socket signed in as A was closed on the switch")
  assert.notEqual(p.relays.get(KEY), first, "and is no longer the pool's")

  const second = await p.ensureRelay(GROUP)
  assert.equal(await read(second), "eose")
  await second.publish(message(B)) // pyramid refuses B's message on a socket signed in as A
  assert.deepEqual(auths(log), [["AUTH", 1, pkA], ["AUTH", 2, pkB]])
  assert.deepEqual(log.filter(e => e[0] === "MISMATCH"), [])
  assert.deepEqual(log.filter(e => e[0] === "REQ").map(e => e[2]), [pkA, pkB], "B's reads were served to B, not to A")
})

check("an A sign-in still being signed at the switch never goes out", async () => {
  const log = []
  p = new LivePool({ websocketImplementation: groupRelay(log) })
  signInAs(A, 300) // A's signer answers slowly: the switch lands while it signs
  const first = await p.ensureRelay(GROUP)
  const ended = read(first)
  await until(() => first.challenge)
  await new Promise(r => setTimeout(r, 100)) // the REQ was refused and A's sign-in is being signed
  signInAs(B)
  await new Promise(r => setTimeout(r, 400)) // A's signature is back by now
  assert.deepEqual(auths(log).filter(e => e[2] === pkA), [], "no AUTH signed by A after the switch to B")
  assert.notEqual(await ended, "eose", "A's read isn't answered as A")

  // The socket was signed in as no one, so B signs in on it (or a fresh one) and nothing of A's is reused.
  const second = await p.ensureRelay(GROUP)
  await second.publish(message(B))
  assert.deepEqual(auths(log).map(e => e[2]), [pkB])
  assert.deepEqual(log.filter(e => e[0] === "MISMATCH"), [])
})

check("signing out drops every signed-in socket too", async () => {
  const log = []
  p = new LivePool({ websocketImplementation: groupRelay(log) })
  signInAs(A)
  const first = await p.ensureRelay(GROUP)
  assert.equal(await read(first), "eose")
  setRelayAuth({})
  assert.equal(first.connected, false)
  assert.equal(p.relays.has(KEY), false)
})

check("no path can send an AUTH signed by the old account (a DM sign-in signs first, then calls auth)", async () => {
  const log = []
  p = new LivePool({ websocketImplementation: groupRelay(log) })
  signInAs(A)
  const relay = await p.ensureRelay(GROUP)
  await until(() => relay.challenge)
  const signedByA = finalizeEvent({ kind: 22242, created_at: Math.floor(Date.now() / 1000), tags: [["relay", GROUP], ["challenge", relay.challenge]], content: "" }, A)
  signInAs(B) // the socket isn't signed in yet, so it stays open
  relay.auth(async () => signedByA).catch(() => {})
  await new Promise(r => setTimeout(r, 100))
  assert.deepEqual(auths(log), [], "A's AUTH never reached the relay")
  assert.equal(relay.connected, false, "and that socket was dropped")
})

check("a bunker listening on a relay the old account signed in on is listening again after the switch", async () => {
  const log = []
  p = new LivePool({ websocketImplementation: groupRelay(log) })
  p.keepForSigner([GROUP])
  signInAs(A)
  assert.equal(await read(await p.ensureRelay(GROUP)), "eose") // socket 1 is signed in as A
  // B's bunker (nostr-tools BunkerSigner's listener, as AccountsScreen builds it before the switch lands).
  const closes = []
  const bunker = {
    bp: { relays: [GROUP + "/"] },
    setupSubscription() { this.subCloser = p.subscribe([GROUP], { kinds: [24133], limit: 0 }, { onclose: r => closes.push(r) }) },
  }
  bunker.setupSubscription()
  await until(() => log.some(e => e[0] === "SIGNER-REQ"))
  setRelayAuth({ session: { method: "nip46", pubkey: pkB }, signer: wrap(Promise.resolve(bunker), { pubkey: pkB }) })
  await until(() => log.filter(e => e[0] === "SIGNER-REQ").length === 2)
  assert.deepEqual(log.filter(e => e[0] === "SIGNER-REQ"), [["SIGNER-REQ", 1], ["SIGNER-REQ", 2]], "listening again, on a fresh socket")
  assert.equal(p.relays.get(KEY)?.connected, true)
  assert.deepEqual(auths(log), [["AUTH", 1, pkA]])
})
