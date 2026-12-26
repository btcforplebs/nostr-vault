// One-tap join part 1 (RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md), the engine: a group page for a group you're not in
// reads its details and publishes nothing; a closed group's request the relay took stays as "Requested" until an admin
// lets you in (then it is the group), and Cancel takes it back. In-memory NIP-29 relay, throwaway keys.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { isOwnRelay, resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import { cancelRequest, getGroups, groupNet, groupTimings, JOIN_PENDING, joinGroup, previewGroup, resetGroups, startGroups } from "../src/net/groups.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { groupNotices } from "../src/net/group-notify.js"
import { unreadGroups } from "../src/net/group-seen.js"
import { nip29Relays } from "./nip29-fake-relay.mjs"

const mem = new Map()
Object.defineProperty(globalThis, "localStorage", { configurable: true, value: {
  getItem: k => mem.get(k) ?? null, setItem: (k, v) => mem.set(k, String(v)), removeItem: k => mem.delete(k), clear: () => mem.clear(),
} })
const check = (name, fn) => test(name, { timeout: 8000 }, fn)
const realWS = pool._WebSocket
after(() => { pool._WebSocket = realWS; resetGroups(); pool.destroy() })

const RELAY_SK = generateSecretKey(), RELAY_PK = getPublicKey(RELAY_SK), STRANGER = generateSecretKey()
const A = generateSecretKey(), me = getPublicKey(A)
const URL1 = "wss://groups.test"
const ref = id => groupRef(URL1, id).ref
const until = async (f, ms = 3000) => { for (let i = 0; i * 20 < ms && !f(); i++) await new Promise(r => setTimeout(r, 20)); return f() }
const sleep = ms => new Promise(r => setTimeout(r, ms))
const st = id => getGroups().groups.get(groupKey(ref(id)))
const requested = () => getGroups().requests.map(r => r.ref.id)

let log, R, ctx
function signIn() {
  const session = { method: "nip07", pubkey: me }, signer = { signEvent: async t => finalizeEvent(t, A) }
  setRelayAuth({ session, signer })
  startGroups((ctx = { session, signer, account: null, vault: null }))
}
const events = kind => log.filter(e => e[0] === "EVENT" && (kind == null || e[2] === kind))

beforeEach(() => {
  resetGroups(); resetRelayAuth()
  for (const r of [...pool.relays.values()]) r.close()
  pool.relays.clear()
  log = []
  R = nip29Relays({ log, relaySk: RELAY_SK })
  pool._WebSocket = R.Sock
  groupTimings.send = 600; groupTimings.join = 500; groupTimings.connect = 500; groupTimings.backoffMax = 200; groupTimings.nip11 = 300
  groupNet.fetch = async () => ({ json: async () => ({ pubkey: RELAY_PK }) })
  globalThis.localStorage?.clear?.()
})

check("preview: the name and members load, nothing is signed or sent, no sign-in, and closing it closes the REQ", async () => {
  const friend = getPublicKey(generateSecretKey())
  R.group(URL1, "club", { members: [friend], private: true })
  signIn()
  const release = previewGroup(ref("club"))
  assert.ok(await until(() => st("club")?.info?.name === "Group club" && st("club")?.members?.length === 1))
  assert.equal(events().length, 0, "no EVENT")
  assert.equal(log.filter(e => e[0] === "AUTH").length, 0, "no AUTH: previewing isn't signing in")
  assert.ok(!isOwnRelay(URL1), "the previewed relay isn't one the account signs in to")
  assert.equal(getGroups().entries.length, 0)
  assert.ok(!log.some(e => e[0] === "REQ" && JSON.stringify(e).includes('"#h"')), "no chat REQ: it is private")
  release()
  assert.ok(await until(() => log.some(e => e[0] === "CLOSE")), "its REQ closes")
  assert.equal(st("club"), undefined)
})

const chatReq = () => log.filter(e => e[0] === "REQ" && JSON.stringify(e).includes('"kinds":[9]'))
check("preview of a group that isn't private reads its chat while the page is open: no row, no alert, nothing saved, gone after", async () => {
  R.group(URL1, "open0")
  R.inject(URL1, finalizeEvent({ kind: 9, created_at: Math.floor(Date.now() / 1000) - 5, tags: [["h", "open0"]], content: "hello" }, STRANGER))
  signIn()
  const release = previewGroup(ref("open0")), second = previewGroup(ref("open0"))
  assert.ok(await until(() => st("open0")?.messages.length === 1 && st("open0").loaded))
  assert.equal(chatReq().length, 1)
  assert.equal(getGroups().entries.length, 0)
  const g = getGroups()
  assert.deepEqual(groupNotices(g, me, { mark: 1 }).notices, [])
  assert.equal(unreadGroups(g).size, 0)
  assert.equal(events().length, 0); assert.equal(log.filter(e => e[0] === "AUTH").length, 0)
  second(); assert.equal(st("open0").messages.length, 1, "still open once")
  release()
  assert.equal(st("open0"), undefined)
  resetGroups()
  assert.ok(![...mem.values()].some(v => v.includes("open0")), "nothing kept in this browser")
})

check("a requested group's page: closing it drops the chat and its REQ, the request stays", async () => {
  R.group(URL1, "shut", { closed: true, queue: true })
  R.inject(URL1, finalizeEvent({ kind: 9, created_at: Math.floor(Date.now() / 1000) - 5, tags: [["h", "shut"]], content: "hello" }, STRANGER))
  signIn()
  const release = previewGroup(ref("shut"))
  assert.equal((await joinGroup(ref("shut"), "")).state, "requested")
  assert.ok(await until(() => st("shut")?.messages.length === 1))
  release()
  assert.equal(st("shut").messages.length, 0)
  assert.deepEqual(requested(), ["shut"])
})

check("preview then Join on an open group: one tap, it's a row, and the page's release keeps it", async () => {
  R.group(URL1, "open1")
  signIn()
  const release = previewGroup(ref("open1"))
  assert.equal((await joinGroup(ref("open1"), "")).state, "joined")
  release()
  await sleep(50)
  assert.deepEqual(getGroups().entries.map(e => e.ref.id), ["open1"])
  assert.ok(st("open1"), "still watched")
})

check("closed group, Join with the link's code: joined", async () => {
  R.group(URL1, "shut", { closed: true, codes: ["k3y"] })
  signIn()
  assert.equal((await joinGroup(ref("shut"), "k3y")).state, "joined")
  assert.deepEqual(requested(), [])
})

check("closed group, Request: kept as Requested (not a failure), saved, and an admin's approval turns it into the group", async () => {
  R.group(URL1, "shut", { closed: true, queue: true })
  signIn()
  const r = await joinGroup(ref("shut"), "")
  assert.deepEqual(r, { state: "requested", reason: "" })
  assert.deepEqual(requested(), ["shut"])
  assert.equal(getGroups().entries.length, 0, "not a row yet: a request isn't membership")
  assert.ok(isOwnRelay(URL1), "the relay the user asked to join may sign in")
  assert.ok(JSON.parse(mem.get(`nv-group-requests-v1:${me}`)).some(x => x.id === "shut"), "saved in this browser")
  R.approve(URL1, "shut", me)
  assert.ok(await until(() => getGroups().entries.some(e => e.ref.id === "shut")), "the 9000 makes it the group")
  assert.deepEqual(requested(), [])
  assert.deepEqual(JSON.parse(mem.get(`nv-group-requests-v1:${me}`)), [])
})

check("an approval while the page was closed is found on the next sign-in", async () => {
  R.group(URL1, "shut", { closed: true, queue: true })
  signIn()
  assert.equal((await joinGroup(ref("shut"), "")).state, "requested")
  resetGroups() // the page closes; localStorage stays
  for (const r of [...pool.relays.values()]) r.close()
  pool.relays.clear()
  R.approve(URL1, "shut", me)
  signIn()
  assert.deepEqual(requested(), ["shut"], "the saved request comes back")
  assert.ok(await until(() => getGroups().entries.some(e => e.ref.id === "shut")), "and the stored 9000 completes it")
})

check("a stranger's 9000 naming me doesn't approve a request", async () => {
  R.group(URL1, "shut", { closed: true, queue: true })
  signIn()
  await joinGroup(ref("shut"), "")
  R.inject(URL1, finalizeEvent({ kind: 9000, created_at: Math.floor(Date.now() / 1000), tags: [["h", "shut"], ["p", me, "member"]], content: "" }, STRANGER))
  await sleep(200)
  assert.deepEqual(requested(), ["shut"])
  assert.equal(getGroups().entries.length, 0)
})

check("Cancel request: a 9022 goes out and the request is gone", async () => {
  R.group(URL1, "shut", { closed: true, queue: true })
  signIn()
  await joinGroup(ref("shut"), "")
  assert.equal((await cancelRequest(ref("shut"))).state, "sent")
  assert.equal(events(9022).length, 1)
  assert.deepEqual(requested(), [])
  assert.ok(!isOwnRelay(URL1), "no longer signed in for it")
})

check("Cancel on relay29, which refuses a non-member's 9022 (\"unknown member\"): the request is gone all the same", async () => {
  R.group(URL1, "shut", { closed: true, queue: true, strictLeave: true })
  signIn()
  await joinGroup(ref("shut"), "")
  assert.equal((await cancelRequest(ref("shut"))).state, "sent")
  assert.deepEqual(requested(), [])
})

check("Cancel that the relay refuses for another reason keeps the request and says why", async () => {
  R.group(URL1, "shut", { closed: true, queue: true })
  signIn()
  await joinGroup(ref("shut"), "")
  R.stateOf(URL1).groups.get("shut").silent = true
  const r = await cancelRequest(ref("shut"))
  assert.equal(r.state, "failed")
  assert.deepEqual(requested(), ["shut"])
})

check("a relay with no NIP-11 key: a taken request still fails (nothing could ever confirm it)", async () => {
  groupNet.fetch = async () => { throw new Error("no NIP-11") }
  R.group(URL1, "shut", { closed: true, queue: true })
  signIn()
  const r = await joinGroup(ref("shut"), "")
  assert.equal(r.state, "failed")
  assert.notEqual(r.reason, JOIN_PENDING)
  assert.deepEqual(requested(), [])
})
