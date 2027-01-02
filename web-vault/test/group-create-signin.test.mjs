// Create on a relay that wants a sign-in first (Logen 2027-01-02; RESEARCH/NV_GROUP_CREATE_SIGNIN_AND_PICTURE_2027_01_02.md
// §1): a bunker account's tap on Create asks its signer once for that relay's sign-in, then sends the 9007 once more on
// the same connection. Nothing else asks. The real engine (groups-admin.js, groups.js, relay-auth.js, pool.js) against
// an in-memory relay shaped like pyramid: no AUTH at connect; an EVENT before the sign-in gets ["AUTH", c] and then
// OK false "auth-required: …". No network.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { AUTH_WAIT } from "../src/net/dm-read-auth.js"
import { CREATE_SIGN_IN_NEEDED, resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import { NOT_CONNECTED, groupNet, groupTimings, resetGroups, setGroupsTestRelay, startGroups } from "../src/net/groups.js"
import { createGroup, removeMember } from "../src/net/groups-admin.js"
import { groupRef } from "../src/net/group-ref.js"

const mem = new Map()
Object.defineProperty(globalThis, "localStorage", { configurable: true, value: {
  getItem: k => mem.get(k) ?? null, setItem: (k, v) => mem.set(k, String(v)), removeItem: k => mem.delete(k), clear: () => mem.clear(),
} })
const realWS = pool._WebSocket, realWait = AUTH_WAIT.nip46
after(() => { pool._WebSocket = realWS; AUTH_WAIT.nip46 = realWait; resetGroups(); pool.destroy() })

const RELAY_PK = getPublicKey(generateSecretKey())
const A = generateSecretKey(), me = getPublicKey(A)
const URL1 = "wss://pyramid.test", OTHER = "wss://other.test"
const DETAILS = { name: "Walkers", about: "", picture: "", closed: false }
let log = [], opens = 0, relayOpts = {}

class Pyramid {
  static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
  constructor(url) { this.url = url; this.readyState = 0; this.authed = false; this.challenge = `c${++opens}`; setTimeout(() => { this.readyState = 1; this.onopen?.() }) }
  reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
  send(raw) {
    const [type, a] = JSON.parse(raw)
    if (type === "AUTH") {
      const ok = a.kind === 22242 && verifyEvent(a) && a.tags.some(t => t[0] === "challenge" && t[1] === this.challenge)
      this.authed ||= ok; log.push(["AUTH", ok, this.url]); return this.reply(["OK", a.id, ok, ok ? "" : "auth-required: bad"])
    }
    if (type === "REQ") return this.reply(["EOSE", a])
    if (type === "EVENT") {
      const ok = this.authed && !relayOpts.alwaysRefuse
      log.push(["EVENT", a.kind, ok, this.url])
      if (!ok) this.reply(["AUTH", this.challenge])
      return this.reply(["OK", a.id, ok, ok ? "" : "auth-required: must authenticate before creating a group"])
    }
  }
  close() { this.readyState = 3; this.onclose?.({}) }
}

/** A signer: `answer` decides each sign-in (kind 22242): "yes", "no" (declined) or "never" (no answer). */
function signerOf(answers, asked) {
  return { signEvent: async t => {
    if (t.kind === 22242) {
      asked.n++
      const a = answers.shift() ?? "yes"
      if (a === "no") throw new Error("user declined")
      if (a === "never") return new Promise(() => {})
    }
    return finalizeEvent(t, A)
  } }
}
function signIn(method, answers = []) {
  const asked = { n: 0 }
  const session = { method, pubkey: me }, signer = signerOf(answers, asked)
  setRelayAuth({ session, signer })
  startGroups({ session, signer, account: null, vault: null })
  return asked
}
const creates = () => log.filter(l => l[0] === "EVENT" && l[1] === 9007)

beforeEach(() => {
  resetGroups(); resetRelayAuth()
  for (const r of [...pool.relays.values()]) r.close()
  pool.relays.clear()
  pool.setNeverConnect([])
  pool._WebSocket = Pyramid
  setGroupsTestRelay(false)
  groupTimings.send = 1500; groupTimings.connect = 500; groupTimings.nip11 = 300
  AUTH_WAIT.nip46 = 1500
  groupNet.fetch = async () => ({ json: async () => ({ self: RELAY_PK }) })
  log = []; opens = 0; relayOpts = {}
  globalThis.localStorage.clear()
})

test("signer approves: asked once, the 9007 is sent once more and the group is made", { timeout: 10000 }, async () => {
  const asked = signIn("nip46", ["yes"]), told = []
  const r = await createGroup(URL1, DETAILS, { id: "g1", onAsk: () => told.push(1) })
  assert.equal(r.state, "created")
  assert.equal(asked.n, 1)
  assert.equal(told.length, 1)
  assert.deepEqual(creates().map(l => l[2]), [false, true])
  assert.equal(opens, 1, "the same connection throughout")
})

test("signer declines: not created, the sign-in wording, and the next tap asks again", { timeout: 10000 }, async () => {
  const asked = signIn("nip46", ["no", "yes"])
  const r = await createGroup(URL1, DETAILS, { id: "g2" })
  assert.deepEqual(r, { state: "failed", reason: CREATE_SIGN_IN_NEEDED })
  assert.equal(asked.n, 1)
  assert.deepEqual(creates().map(l => l[2]), [false], "never sent again without the sign-in")
  const again = await createGroup(URL1, DETAILS, { id: "g3" })
  assert.equal(again.state, "created")
  assert.equal(asked.n, 2, "one ask per tap")
})

test("signer never answers: not created once its wait is up, asked once", { timeout: 10000 }, async () => {
  AUTH_WAIT.nip46 = 400
  const asked = signIn("nip46", ["never"])
  const r = await createGroup(URL1, DETAILS, { id: "g4" })
  assert.deepEqual(r, { state: "failed", reason: CREATE_SIGN_IN_NEEDED })
  assert.equal(asked.n, 1)
  assert.deepEqual(creates().map(l => l[2]), [false])
})

test("the relay refuses again after the sign-in: one ask, one resend, then its refusal", { timeout: 10000 }, async () => {
  relayOpts.alwaysRefuse = true
  const asked = signIn("nip46", ["yes", "yes"])
  const r = await createGroup(URL1, DETAILS, { id: "g5" })
  assert.equal(r.state, "failed")
  assert.match(r.reason, /asks you to sign in first/)
  assert.equal(asked.n, 1)
  assert.deepEqual(creates().map(l => l[2]), [false, false], "sent twice, never a loop")
})

test("key in Vault: signs in on its own as before, the create message never shows", { timeout: 10000 }, async () => {
  const asked = signIn("local"), told = []
  const r = await createGroup(URL1, DETAILS, { id: "g6", onAsk: () => told.push(1) })
  assert.equal(r.state, "created")
  assert.equal(asked.n, 1)
  assert.equal(told.length, 0)
})

test("no other request asks the signer: an admin action on a relay that wants a sign-in just fails", { timeout: 10000 }, async () => {
  const asked = signIn("nip46", ["yes"])
  const why = await removeMember(groupRef(URL1, "g7").ref, "c".repeat(64))
  assert.match(why, /asks you to sign in first/)
  assert.equal(asked.n, 0)
  // And a create on one relay never asks for another: the ask is for the 9007 and its own relay only.
  const r = await createGroup(OTHER, DETAILS, { id: "g8" })
  assert.equal(r.state, "created")
  assert.equal(asked.n, 1)
  assert.deepEqual(log.filter(l => l[0] === "AUTH").map(l => l[2].replace(/\/$/, "")), [OTHER], "the only sign-in is on the create's own relay")
})

test("a relay on Never Connect stays off: nothing is sent and nothing asked", { timeout: 10000 }, async () => {
  pool.setNeverConnect([URL1])
  const asked = signIn("nip46", ["yes"])
  const r = await createGroup(URL1, DETAILS, { id: "g9" })
  assert.deepEqual(r, { state: "failed", reason: NOT_CONNECTED })
  assert.equal(asked.n, 0)
  assert.equal(opens, 0)
})
