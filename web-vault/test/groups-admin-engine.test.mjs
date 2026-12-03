// Group admin actions through the real engine (net/groups-admin.js + groups.js) against an in-memory relay that OKs
// every event and records who signed it. Tron #3017 MUST: an account switch during the one-second wait between admin
// events must never sign or publish as the new account. Plus the LOW: a toggle right after an edit starts from what
// the edit set, not the relay's older 39000.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import { ACCOUNT_CHANGED, groupNet, groupTimings, resetGroups, setGroupsTestRelay, startGroups } from "../src/net/groups.js"
import { createGroup, currentDetails, editGroup, removeMember, setInviteOnly } from "../src/net/groups-admin.js"
import { groupRef } from "../src/net/group-ref.js"

const mem = new Map()
Object.defineProperty(globalThis, "localStorage", { configurable: true, value: {
  getItem: k => mem.get(k) ?? null, setItem: (k, v) => mem.set(k, String(v)), removeItem: k => mem.delete(k), clear: () => mem.clear(),
} })
const realWS = pool._WebSocket
after(() => { pool._WebSocket = realWS; resetGroups(); pool.destroy() })

const RELAY_SK = generateSecretKey(), RELAY_PK = getPublicKey(RELAY_SK)
const A = generateSecretKey(), B = generateSecretKey()
const URL1 = "wss://admin.test"
const sleep = ms => new Promise(r => setTimeout(r, ms))
/** Starts just after a second ticks over, so the wait for the next second is long enough to switch accounts inside it. */
const freshSecond = () => sleep(1000 - (Date.now() % 1000) + 10)
let got = [], stored = [], tagsOf = []

/** A relay that OKs every EVENT (recording [kind, pubkey]) and answers each REQ with what it stored. */
class Sock {
  static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
  constructor(url) { this.url = url; this.readyState = 0; setTimeout(() => { this.readyState = 1; this.onopen?.() }) }
  reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
  send(raw) {
    const [type, a, ...rest] = JSON.parse(raw)
    if (type === "REQ") {
      for (const ev of stored) if (rest.some(f => f.kinds?.includes(ev.kind) && f["#d"]?.includes(ev.tags.find(t => t[0] === "d")?.[1]))) this.reply(["EVENT", a, ev])
      return this.reply(["EOSE", a])
    }
    if (type === "EVENT") { got.push([a.kind, a.pubkey]); tagsOf.push(a.tags); this.reply(["OK", a.id, true, ""]) }
  }
  close() { this.readyState = 3; this.onclose?.({}) }
}

function signIn(sk) {
  const session = { method: "nip07", pubkey: getPublicKey(sk) }
  const signer = { signEvent: async t => finalizeEvent(t, sk) }
  setRelayAuth({ session, signer })
  startGroups({ session, signer, account: null, vault: null })
}
const ref = id => groupRef(URL1, id).ref

beforeEach(() => {
  resetGroups(); resetRelayAuth()
  for (const r of [...pool.relays.values()]) r.close()
  pool.relays.clear()
  pool._WebSocket = Sock
  setGroupsTestRelay(false)
  groupTimings.send = 1500; groupTimings.connect = 500; groupTimings.nip11 = 300
  groupNet.fetch = async () => ({ json: async () => ({ self: RELAY_PK }) })
  got = []; stored = []; tagsOf = []
  globalThis.localStorage.clear()
})

test("a switch during the wait between two admin events signs nothing as the new account", { timeout: 8000 }, async () => {
  signIn(A)
  const r = ref("g1"), b = getPublicKey(B)
  await freshSecond()
  assert.equal(await removeMember(r, "c".repeat(64)), null)
  const second = removeMember(r, "d".repeat(64)) // waits for the next second
  await sleep(50)
  signIn(B)
  assert.equal(await second, ACCOUNT_CHANGED)
  await sleep(100)
  assert.deepEqual(got.map(([k]) => k), [9001])
  assert.ok(!got.some(([, pk]) => pk === b), "nothing signed by the account switched to")
})

test("a switch during a create's 9002 wait: the 9002 is never signed as the new account", { timeout: 8000 }, async () => {
  signIn(A)
  const a = getPublicKey(A), b = getPublicKey(B)
  await freshSecond()
  const made = createGroup(URL1, { name: "x", about: "", picture: "", closed: false }, { id: "newgroup1" })
  // Once the 9007 is out the create waits for the next second before the 9002.
  for (let i = 0; i < 100 && !got.length; i++) await sleep(10)
  signIn(B)
  const res = await made
  assert.equal(res.state, "failed")
  assert.equal(res.reason, ACCOUNT_CHANGED)
  await sleep(100)
  assert.deepEqual(got, [[9007, a]])
  assert.ok(!got.some(([, pk]) => pk === b))
})

test("the toggle right after an edit starts from the edit, not the relay's older 39000", { timeout: 8000 }, async () => {
  const id = "slow1"
  stored = [finalizeEvent({ kind: 39000, created_at: Math.floor(Date.now() / 1000) - 60, content: "", tags: [["d", id], ["name", "Old"], ["about", "old"]] }, RELAY_SK)]
  // The account is in the group (a row), so its metadata is read.
  globalThis.localStorage.clear()
  signIn(A)
  const { groupAdminKit: K } = await import("../src/net/groups.js")
  K.added(ref(id), "Old")
  for (let i = 0; i < 100 && K.state(ref(id))?.metadataTags == null; i++) await sleep(10)
  assert.equal(K.state(ref(id))?.info?.name, "Old")
  assert.equal(await editGroup(ref(id), { name: "New", about: "new", picture: "", closed: false }), null)
  // The relay here never sends a newer 39000 (a slow relay): the toggle must still keep "New".
  assert.deepEqual(currentDetails(ref(id)), { name: "New", about: "new", picture: "", closed: false })
  got = []; tagsOf = []
  assert.equal(await setInviteOnly(ref(id), true), null)
  assert.deepEqual(got.map(([k]) => k), [9002])
  const t = tagsOf[0]
  assert.deepEqual(t.find(x => x[0] === "name"), ["name", "New"])
  assert.deepEqual(t.find(x => x[0] === "about"), ["about", "new"])
  assert.ok(t.some(x => x[0] === "closed"))
})
