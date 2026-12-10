// Runtime weight round 3 (RESEARCH/NV_WEB_RUNTIME_WEIGHT_2026_12_10.md, 53 REQs open): each group's REQs fold into its
// relay's one live REQ once they reach EOSE (net/group-fold.js); a failed NIP-11 isn't asked again until a dial gets
// through.
// In-memory NIP-29 relay, throwaway keys, nothing leaves the process.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import { getGroups, groupNet, groupTimings, joinGroup, readGroupChat, resetGroups, setGroupsTestRelay, startGroups } from "../src/net/groups.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { nip29Relays } from "./nip29-fake-relay.mjs"
import { liveFilters, routeLive, FOLD_SLACK } from "../src/net/group-fold.js"

const mem = new Map()
Object.defineProperty(globalThis, "localStorage", { configurable: true, value: {
  getItem: k => mem.get(k) ?? null, setItem: (k, v) => mem.set(k, String(v)), removeItem: k => mem.delete(k), clear: () => mem.clear(),
} })
const check = (name, fn) => test(name, { timeout: 10000 }, fn)
const realWS = pool._WebSocket
after(() => { pool._WebSocket = realWS; resetGroups(); pool.destroy() })

const RELAY_SK = generateSecretKey(), RELAY_PK = getPublicKey(RELAY_SK)
const A = generateSecretKey(), B = generateSecretKey()
const me = getPublicKey(A)
const URL1 = "wss://groups.test"
const ref = id => groupRef(URL1, id).ref
const until = async (f, ms = 3000) => { for (let i = 0; i * 20 < ms && !f(); i++) await new Promise(r => setTimeout(r, 20)); return f() }
const sleep = ms => new Promise(r => setTimeout(r, ms))
let log, R, lastCtx
function signIn() {
  const session = { method: "nip07", pubkey: me }, signer = { signEvent: async t => finalizeEvent(t, A) }
  setRelayAuth({ session, signer })
  startGroups((lastCtx = { session, signer, account: null, vault: null }))
}
/** Our REQs on the relay's one live socket, by what they ask: content (kind 9 + 9005), history (with kind 7). */
const reqs = () => [...[...R.stateOf(URL1).sockets].flatMap(s => [...s.subs.values()])]
/** Every REQ the relay was sent, open or not (a group's own REQ is closed once it folds into the live one). */
const sent = () => log.filter(e => e[0] === "REQ").map(e => e[3])
/** The relay's one live REQ: everything new for every folded group (group-fold.js). */
const isLive = fs => fs.some(f => f.since && (f["#h"] || f["#d"]) && !f.limit)
const isHistory = fs => fs.some(f => f.kinds?.includes(7))
const isContent = fs => !isHistory(fs) && !isLive(fs) && fs.some(f => f.kinds?.includes(9))
const say = (text, id = "g1", at = Math.floor(Date.now() / 1000)) => R.inject(URL1, finalizeEvent({ kind: 9, created_at: at, content: text, tags: [["h", id]] }, B))

beforeEach(() => {
  resetGroups(); resetRelayAuth(); setGroupsTestRelay(false)
  for (const r of [...pool.relays.values()]) r.close()
  pool.relays.clear()
  log = []
  R = nip29Relays({ log, relaySk: RELAY_SK })
  pool._WebSocket = R.Sock
  groupTimings.send = 600; groupTimings.join = 900; groupTimings.connect = 300; groupTimings.backoffMax = 40; groupTimings.nip11 = 200
  groupTimings.parkAfter = 5; groupTimings.markSave = 20
  groupNet.fetch = async () => ({ json: async () => ({ pubkey: RELAY_PK }) })
  globalThis.localStorage?.clear?.()
})

check("liveFilters: metadata by #d, chat by #h, from the oldest liveFrom less the slack; routeLive by kind and tag", () => {
  const a = { role: "metadata", ref: ref("a"), liveFrom: 1000 }, b = { role: "content", ref: ref("b"), liveFrom: 2000 }
  const c = { role: "content", ref: ref("a"), liveFrom: 1500 }
  assert.deepEqual(liveFilters([]), [])
  assert.deepEqual(liveFilters([a, b, c]), [
    { kinds: [39000, 39001, 39002], "#d": ["a"], since: 1000 - FOLD_SLACK },
    { kinds: [39004], "#d": ["a"], since: 1000 - FOLD_SLACK }, // relay29 refuses 39004 mixed with 39000-39002
    { kinds: [9, 9005], "#h": ["a", "b"], since: 1000 - FOLD_SLACK },
  ])
  assert.equal(routeLive({ kind: 9, tags: [["h", "b"]] }, [a, b, c]), b)
  assert.equal(routeLive({ kind: 39002, tags: [["d", "a"]] }, [a, b, c]), a)
  assert.equal(routeLive({ kind: 39000, tags: [["d", "b"]] }, [a, b, c]), null, "b's metadata isn't folded")
  assert.equal(routeLive({ kind: 7, tags: [["h", "a"]] }, [a, b, c]), null, "reactions only on the open chat's history")
})

check("two joined groups on one relay: their four REQs fold into one live REQ, and a new message reaches the right group", async () => {
  R.group(URL1, "g1", { members: [getPublicKey(B)] }); R.group(URL1, "g2", { members: [getPublicKey(B)] })
  signIn()
  await joinGroup(ref("g1")); await joinGroup(ref("g2"))
  assert.ok(await until(() => reqs().length === 1 && isLive(reqs()[0])), `one REQ open: ${JSON.stringify(reqs())}`)
  const live = reqs()[0]
  assert.deepEqual(live.find(f => f["#h"])["#h"], ["g1", "g2"])
  assert.deepEqual(live.find(f => f["#d"])["#d"], ["g1", "g2"])
  say("hi two", "g2")
  const g = id => getGroups().groups.get(groupKey(ref(id)))
  assert.ok(await until(() => g("g2")?.messages.some(m => m.text === "hi two")), "g2 got it")
  assert.ok(!g("g1").messages.some(m => m.text === "hi two"), "g1 didn't")
})

check("a relay that refuses the live REQ: each group asks on its own again, and still hears new messages", async () => {
  R.group(URL1, "g1", { members: [getPublicKey(B)] }); R.group(URL1, "g2", { members: [getPublicKey(B)] })
  signIn()
  await joinGroup(ref("g1")); await joinGroup(ref("g2"))
  assert.ok(await until(() => reqs().length === 1 && isLive(reqs()[0])))
  const sock = [...R.stateOf(URL1).sockets][0], [id] = [...sock.subs.keys()]
  sock.subs.delete(id)
  sock.reply(["CLOSED", id, "restricted: one filter per group please"])
  assert.ok(await until(() => reqs().filter(isContent).length === 2), "each group's chat REQ is back")
  await sleep(500)
  assert.ok(!reqs().some(isLive), "and nothing folds again on this connection")
  say("still here", "g1")
  assert.ok(await until(() => getGroups().groups.get(groupKey(ref("g1")))?.messages.some(m => m.text === "still here")))
})

check("a dead relay whose NIP-11 failed: asked once, not on every redial; asked again once a dial gets through", async () => {
  R.group(URL1, "g1")
  signIn()
  await joinGroup(ref("g1"))
  // Next visit: the row comes from storage, the relay is down and its NIP-11 can't be fetched.
  resetGroups(); for (const r of [...pool.relays.values()]) r.close(); pool.relays.clear()
  R.kill(URL1)
  let asks = 0
  groupNet.fetch = async () => { asks++; throw new Error("unreachable") }
  signIn()
  assert.ok(await until(() => asks === 1), "asked once with the first dial")
  await sleep(1500) // parkAfter dials
  assert.equal(asks, 1, `no NIP-11 ask on the redials: ${asks}`)
  groupNet.fetch = async () => { asks++; return { json: async () => ({ pubkey: RELAY_PK }) } }
  R.revive(URL1)
  const release = readGroupChat(ref("g1")) // opening the chat dials a parked relay
  assert.ok(await until(() => getGroups().relay(URL1).state === "connected", 3000))
  assert.ok(await until(() => asks === 2), "asked again after the dial got through")
  release()
})
