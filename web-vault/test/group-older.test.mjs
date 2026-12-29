// Scrolling up a group chat asks its relay for older pages until there are none (net/group-older.js).
// In-memory NIP-29 relay, throwaway keys, nothing leaves the process.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import { getGroups, groupNet, groupTimings, joinGroup, readGroupChat, resetGroups, setGroupsTestRelay, startGroups } from "../src/net/groups.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { groupOlder, loadOlderInGroup, olderTimings } from "../src/net/group-older.js"
import { nip29Relays } from "./nip29-fake-relay.mjs"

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
const sent = () => log.filter(e => e[0] === "REQ").map(e => e[3])
const say = (text, at) => R.inject(URL1, finalizeEvent({ kind: 9, created_at: at, content: text, tags: [["h", "g1"]] }, B))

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

check("older pages come until the relay has nothing older; a silent relay is a failure that can be asked again", async () => {
  R.group(URL1, "g1", { limits: true, members: [getPublicKey(B)] })
  const t = Math.floor(Date.now() / 1000) - 10_000, N = 430
  for (let i = 0; i < N; i++) say(`m${i}`, t + i)
  signIn()
  await joinGroup(ref("g1"))
  const r = ref("g1"), g = () => getGroups().groups.get(groupKey(r)), at = () => g().messages.map(m => m.at - t)
  await loadOlderInGroup(r)
  assert.ok(!sent().some(fs => fs[0].until), "nothing is asked while the chat isn't open")
  const close = readGroupChat(r)
  assert.ok(await until(() => g()?.messages.length === 200))
  await until(() => sent().some(fs => fs.some(f => f.kinds?.includes(7)))); await sleep(30)
  // Silent: nothing it says counts as the end.
  olderTimings.wait = 60; olderTimings.extras = 60
  const relay = pool.relays.get(URL1 + "/") ?? [...pool.relays.values()][0], ask = relay.subscribe
  relay.subscribe = () => ({ close() {} })
  await loadOlderInGroup(r)
  assert.equal(groupOlder(r).failed, "groups.test"); assert.equal(groupOlder(r).done, false)
  relay.subscribe = ask; olderTimings.wait = 2000; olderTimings.extras = 500
  await loadOlderInGroup(r)
  assert.equal(g().messages.length, 200, "not asked again on its own")
  await loadOlderInGroup(r, { retry: true })
  assert.ok(g().messages.length > 200 && g().messages.length <= 300)
  for (let i = 0; i < 10 && !groupOlder(r).done; i++) await loadOlderInGroup(r)
  assert.deepEqual(at(), Array.from({ length: N }, (_, i) => i))
  assert.equal(groupOlder(r).done, true)
  close()
})
