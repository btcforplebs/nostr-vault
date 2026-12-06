// W-O9: the pool signs in (NIP-42) only to relays in the user's own lists (kind 10002 Your relays, kind 10050
// Messages), automatically with a key in the app, on `Sign in now` with a bunker; one sign-in per connection, the
// refused REQ or EVENT sent once more after the OK, never a loop. All in memory: no network.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import { LivePool, pool } from "../src/net/pool.js"
import { setRelayAuth, sawEvent, isOwnRelay, signInMode, signInNow, canSignInNow, resetRelayAuth, publishSignedIn, SIGN_IN_FAILED, heldPostSends, forgetAuthRetry } from "../src/net/relay-auth.js"
import { getRelayStatus, resetRelayStatus } from "../src/net/relay-status.js"

after(() => pool.destroy())
// A broken sign-in can leave a read waiting forever: it fails on time instead.
const check = (name, fn) => test(name, { timeout: 5000 }, fn)

const A = generateSecretKey(), B = generateSecretKey()
const me = getPublicKey(A)
const OWN = "wss://own.example", MSG = "wss://inbox.example", LOOKUP = "wss://lookup.example"
const NOTE = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "x" }, generateSecretKey())

// A relay that wants AUTH before it answers anything: sends its challenge on connect, closes every REQ and refuses
// every EVENT with auth-required until a valid AUTH from `owner` lands. `newChallengeEveryReq`: a hostile relay that
// hands out a fresh challenge with every refusal (the loop Tron found in #879). `log` records what it saw.
function authRelay(owner, log, { refuseAuth = false, alwaysRefuse = false, newChallengeEveryReq = false } = {}) {
  let n = 0
  return class FakeSocket {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor(url) {
      this.url = url; this.readyState = 0; this.authed = false; this.challenge = `chal-${++n}`; log.push(["OPEN", url])
      setTimeout(() => { this.readyState = 1; this.onopen?.(); this.reply(["AUTH", this.challenge]) })
    }
    reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
    send(raw) {
      const [type, a, b] = JSON.parse(raw)
      if (type === "AUTH") {
        const ok = !refuseAuth && a.kind === 22242 && verifyEvent(a) && a.pubkey === owner && a.tags.some(t => t[0] === "challenge" && t[1] === this.challenge)
        this.authed ||= ok; log.push(["AUTH", ok, this.url]); return this.reply(["OK", a.id, ok, ok ? "" : "auth-required: bad auth"])
      }
      if (type === "REQ") {
        const in_ = this.authed && !alwaysRefuse
        log.push(["REQ", in_, a, b])
        if (!in_) {
          if (newChallengeEveryReq) this.reply(["AUTH", (this.challenge = `chal-${++n}`)])
          return this.reply(["CLOSED", a, "auth-required: sign in first"])
        }
        this.reply(["EVENT", a, NOTE])
        return this.reply(["EOSE", a])
      }
      if (type === "EVENT") {
        const in_ = this.authed && !alwaysRefuse
        log.push(["EVENT", in_, a.id])
        return this.reply(["OK", a.id, in_, in_ ? "" : "auth-required: sign in first"])
      }
      if (type === "CLOSE") log.push(["CLOSE", a])
    }
    close() { this.readyState = 3; this.onclose?.({}) }
  }
}

const signerOf = (sk, { decline = false, count } = {}) => ({ signEvent: async t => { if (t.kind === 22242) { if (count) count.n++; if (decline) throw new Error("user declined") } return finalizeEvent(t, sk) } })
const listsOf = sk => [
  finalizeEvent({ kind: 10002, created_at: 10, tags: [["r", OWN]], content: "" }, sk),
  finalizeEvent({ kind: 10050, created_at: 10, tags: [["relay", MSG]], content: "" }, sk),
]
const until = async f => { for (let i = 0; i < 150 && !f(); i++) await new Promise(r => setTimeout(r, 20)) }
const newPool = (log, opts) => new LivePool({ websocketImplementation: authRelay(me, log, opts) })
const signIn = ({ method = "nip07", signer = signerOf(A) } = {}) => { setRelayAuth({ session: { method, pubkey: me }, signer }); for (const ev of listsOf(A)) sawEvent(ev) }

beforeEach(() => { resetRelayAuth(); resetRelayStatus() })

check("own lists: Your relays and Messages count, a look-up relay and someone else's list don't", () => {
  signIn()
  for (const ev of listsOf(B)) sawEvent(ev) // B's lists: never this account's
  sawEvent(finalizeEvent({ kind: 10002, created_at: 5, tags: [["r", LOOKUP]], content: "" }, A)) // older than the one held
  assert.ok(isOwnRelay(OWN) && isOwnRelay(`${MSG}/`))
  assert.ok(!isOwnRelay(LOOKUP))
  assert.equal(signInMode(OWN), "auto")
  assert.equal(signInMode(LOOKUP), null)
  setRelayAuth({ session: { method: "nip46", pubkey: me }, signer: signerOf(A) })
  assert.equal(signInMode(OWN), "button")
  setRelayAuth({ session: { method: "readonly", pubkey: me }, signer: { readOnly: true } })
  assert.equal(signInMode(OWN), null)
})

check("a read from an own relay signs in once and the refused REQ is sent once more", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    const evs = await p.querySync([OWN], { kinds: [1] }, { maxWait: 3000 })
    assert.deepEqual(evs.map(e => e.id), [NOTE.id])
    assert.equal(count.n, 1)
    assert.deepEqual(log.filter(e => e[0] === "AUTH").map(e => e[1]), [true])
    assert.deepEqual(log.filter(e => e[0] === "REQ").map(e => e[1]), [false, true], "refused, then re-sent once after the OK")
    assert.equal(getRelayStatus(OWN).signIn, "signed-in")
  } finally { p.destroy() }
})

check("three reads on one connection share the one sign-in", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    await Promise.all([1, 2, 3].map(k => p.querySync([OWN], { kinds: [k] }, { maxWait: 3000 })))
    assert.equal(count.n, 1)
    assert.equal(log.filter(e => e[0] === "AUTH").length, 1)
  } finally { p.destroy() }
})

check("a look-up relay that asks is never signed in to: its refusal goes to the caller as it came", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    const reasons = []
    await new Promise(done => p.subscribeMany([LOOKUP], { kinds: [1] }, { onclose: r => { reasons.push(...r.map(x => x?.reason ?? x)); done() } }))
    assert.equal(count.n, 0)
    assert.equal(log.filter(e => e[0] === "AUTH").length, 0)
    assert.match(String(reasons[0]), /^auth-required/)
    assert.equal(getRelayStatus(LOOKUP).signIn, "asked") // what the Relays page shows; nothing signed
  } finally { p.destroy() }
})

check("a relay that still refuses after the sign-in is not asked again: no loop, however many challenges it sends", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log, { alwaysRefuse: true, newChallengeEveryReq: true })
  try {
    const reasons = []
    await new Promise(done => p.subscribeMany([OWN], { kinds: [1] }, { onclose: r => { reasons.push(...r.map(x => x?.reason ?? x)); done() } }))
    await new Promise(r => setTimeout(r, 200))
    assert.equal(count.n, 1, "one signature")
    assert.equal(log.filter(e => e[0] === "AUTH").length, 1)
    assert.equal(log.filter(e => e[0] === "REQ").length, 2, "the REQ and its one re-send")
    assert.match(String(reasons[0]), /^auth-required/)
  } finally { p.destroy() }
})

check("a declined sign-in ends the read at once and isn't asked again until Sign in now", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { decline: true, count }) })
  const p = newPool(log)
  try {
    const reasons = []
    await new Promise(done => p.subscribeMany([OWN], { kinds: [1] }, { onclose: r => { reasons.push(...r.map(x => x?.reason ?? x)); done() } }))
    assert.equal(reasons[0], SIGN_IN_FAILED)
    assert.equal(getRelayStatus(OWN).signIn, "declined")
    await p.querySync([OWN], { kinds: [2] }, { maxWait: 1000 })
    assert.equal(count.n, 1, "declined: not asked on the next read")
    assert.ok(canSignInNow(OWN))
  } finally { p.destroy() }
})

check("a refused EVENT on an own relay is sent once more after the sign-in", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    const mine = finalizeEvent({ kind: 1, created_at: 2, tags: [], content: "hi" }, A)
    await Promise.all(p.publish([OWN], mine))
    assert.deepEqual(log.filter(e => e[0] === "EVENT").map(e => e[1]), [false, true])
    assert.equal(count.n, 1)
  } finally { p.destroy() }
})

check("an EVENT to a relay outside the lists is refused as before, and nothing is signed", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    const mine = finalizeEvent({ kind: 1, created_at: 2, tags: [], content: "hi" }, A)
    await assert.rejects(Promise.all(p.publish([LOOKUP], mine)), /auth-required/)
    assert.equal(count.n, 0)
  } finally { p.destroy() }
})

check("DM reads are left to dm-read-auth.js", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    const reasons = []
    await new Promise(done => p.subscribeMany([MSG], { kinds: [1059], "#p": [me] }, { onclose: r => { reasons.push(...r.map(x => x?.reason ?? x)); done() } }))
    assert.equal(count.n, 0)
    assert.match(String(reasons[0]), /^auth-required/)
  } finally { p.destroy() }
})

check("a bunker is never prompted on its own: the live REQ waits for Sign in now, then is re-sent", async () => {
  const log = [], count = { n: 0 }
  signIn({ method: "nip46", signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    const got = []
    const sub = p.subscribeMany([OWN], { kinds: [1] }, { onevent: ev => got.push(ev.id) })
    await until(() => getRelayStatus(OWN).signIn === "asked")
    await new Promise(r => setTimeout(r, 100))
    assert.equal(count.n, 0, "no prompt by itself")
    assert.ok(canSignInNow(OWN))
    assert.equal(await signInNow(OWN, p), true)
    await until(() => got.length > 0)
    assert.deepEqual(got, [NOTE.id])
    assert.equal(count.n, 1)
    const resent = log.filter(e => e[0] === "REQ" && e[1]).at(-1)[2]
    sub.close()
    await until(() => log.some(e => e[0] === "CLOSE" && e[1] === resent))
    assert.ok(log.some(e => e[0] === "CLOSE" && e[1] === resent), "closing the caller's subscription closes the re-sent REQ")
  } finally { p.destroy() }
})

check("a bunker post refused before Sign in now is sent once more on the tap (gap 3)", async () => {
  const log = [], count = { n: 0 }
  signIn({ method: "nip46", signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    const mine = finalizeEvent({ kind: 1, created_at: 2, tags: [], content: "before the tap" }, A)
    await assert.rejects(Promise.all(p.publish([OWN], mine)), /auth-required/, "the caller still hears the refusal at once")
    assert.equal(count.n, 0, "no prompt by itself")
    assert.equal(await signInNow(OWN, p), true)
    assert.deepEqual(await heldPostSends(), [true])
    assert.deepEqual(log.filter(e => e[0] === "EVENT").map(e => e[1]), [false, true], "refused, then sent once after the tap")
    assert.equal(await signInNow(OWN, p), true)
    assert.deepEqual(await heldPostSends(), [], "a second tap sends nothing again")
  } finally { p.destroy() }
})

check("a bunker post the caller withdrew is not sent on the tap", async () => {
  const log = []
  signIn({ method: "nip46" })
  const p = newPool(log)
  try {
    const mine = finalizeEvent({ kind: 9021, created_at: 2, tags: [], content: "" }, A)
    await assert.rejects(Promise.all(p.publish([OWN], mine)), /auth-required/)
    forgetAuthRetry(mine.id) // groups.js: this join showed "failed" to the user
    assert.equal(await signInNow(OWN, p), true)
    assert.deepEqual(await heldPostSends(), [])
    assert.deepEqual(log.filter(e => e[0] === "EVENT").map(e => e[1]), [false])
  } finally { p.destroy() }
})

check("an account switch drops the held bunker posts", async () => {
  const log = []
  signIn({ method: "nip46" })
  const p = newPool(log)
  try {
    const mine = finalizeEvent({ kind: 1, created_at: 2, tags: [], content: "x" }, A)
    await assert.rejects(Promise.all(p.publish([OWN], mine)), /auth-required/)
    setRelayAuth({ session: { method: "nip46", pubkey: getPublicKey(B) }, signer: signerOf(B) })
    signIn({ method: "nip46" })
    await signInNow(OWN, p)
    assert.deepEqual(await heldPostSends(), [])
  } finally { p.destroy() }
})

check("a bunker's one-shot read still ends on time while it waits", async () => {
  const log = []
  signIn({ method: "nip46" })
  const p = newPool(log)
  try {
    const t = Date.now()
    await p.querySync([OWN], { kinds: [1] }, { maxWait: 600 })
    assert.ok(Date.now() - t < 2000)
  } finally { p.destroy() }
})

check("a reconnect is a new connection and signs in once more", async () => {
  const log = [], count = { n: 0 }
  signIn({ signer: signerOf(A, { count }) })
  const p = newPool(log)
  try {
    await p.querySync([OWN], { kinds: [1] }, { maxWait: 3000 })
    p.close([OWN])
    await p.querySync([OWN], { kinds: [1] }, { maxWait: 3000 })
    assert.equal(count.n, 2)
    assert.equal(log.filter(e => e[0] === "OPEN").length, 2)
  } finally { p.destroy() }
})

check("a list going out counts only when its signature checks out (Tron, #2807)", async () => {
  signIn()
  const relay = { url: OWN }
  const forged = { ...finalizeEvent({ kind: 10002, created_at: 50, tags: [["r", LOOKUP]], content: "" }, A), sig: "0".repeat(128) }
  await publishSignedIn(relay, forged, async () => "")
  assert.ok(!isOwnRelay(LOOKUP), "a forged list adds nothing")
  await publishSignedIn(relay, finalizeEvent({ kind: 10002, created_at: 51, tags: [["r", LOOKUP]], content: "" }, A), async () => "")
  assert.ok(isOwnRelay(LOOKUP), "the user's own signed list does")
})
