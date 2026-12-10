// Runtime weight round 2 (RESEARCH/NV_WEB_RUNTIME_WEIGHT_2026_12_10.md #3, #5): a joined group off screen reads only
// what's new since the last visit; its full history only while its chat is open; a dead group relay is parked.
// In-memory NIP-29 relay, throwaway keys, nothing leaves the process.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import { getGroups, groupNet, groupTimings, joinGroup, readGroupChat, resetGroups, setGroupsTestRelay, startGroups } from "../src/net/groups.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { FIRST_WINDOW, loadSyncMarks } from "../src/net/group-sync.js"
import { nip29Relays } from "./nip29-fake-relay.mjs"
import { unreadGroups } from "../src/net/group-seen.js"
import { groupNotices } from "../src/net/group-notify.js"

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

check("off screen: the newest message and a small first window, no reactions; the next visit asks since what was read", async () => {
  R.group(URL1, "g1", { members: [getPublicKey(B)] })
  const t = Math.floor(Date.now() / 1000) - 100
  say("one", t); say("two", t + 10)
  signIn()
  await joinGroup(ref("g1"))
  const g = () => getGroups().groups.get(groupKey(ref("g1")))
  assert.ok(await until(() => g()?.loaded && g().messages.length === 2))
  const content = sent().find(isContent)
  assert.deepEqual(content, [{ kinds: [9], "#h": ["g1"], limit: FIRST_WINDOW }, { kinds: [9005], "#h": ["g1"], limit: FIRST_WINDOW }])
  assert.ok(!reqs().some(isHistory), "no history REQ while the chat is closed")
  assert.ok(await until(() => loadSyncMarks(me)[groupKey(ref("g1"))] === t + 10), "the newest message read is saved")
  // A live one after the stored ones moves the mark too.
  say("three", t + 20)
  assert.ok(await until(() => loadSyncMarks(me)[groupKey(ref("g1"))] === t + 20))

  // Second visit: same rows from storage, the REQ starts at the mark.
  resetGroups(); for (const r of [...pool.relays.values()]) r.close(); pool.relays.clear()
  log.length = 0
  signIn()
  assert.ok(await until(() => sent().some(isContent)))
  const next = sent().find(isContent)
  assert.deepEqual(next[0], { kinds: [9], "#h": ["g1"], limit: FIRST_WINDOW }, "the last 20 always: unread dot + notify base")
  assert.deepEqual(next[1], { kinds: [9], "#h": ["g1"], limit: 200, since: t + 20 })
  assert.deepEqual(next[2], { kinds: [9005], "#h": ["g1"], limit: 200, since: t + 20 })
  assert.ok(await until(() => g()?.messages.length === 3 && g().messages.at(-1).text === "three"), "the row's last line, and the older ones")
  // Quiet since the last visit (nothing after the mark), and the three readers of the held messages still work (Tom):
  const key = groupKey(ref("g1"))
  globalThis.localStorage.setItem(`nv-group-seen:${me}`, JSON.stringify({ [key]: t + 10 }))
  assert.ok(unreadGroups(getGroups()).has(key), "unread dot: B's message after what was seen")
  const n = groupNotices(getGroups(), me, { mark: t + 5, seen: { [key]: t + 10 }, now: t + 100 })
  assert.equal(n.notices.length, 1, "notify base: the one after seen")
  assert.equal(n.mark, t + 20)
})

check("the chat open: its history and reactions are read; closed: that REQ is closed and the background one stays", async () => {
  R.group(URL1, "g1")
  signIn()
  await joinGroup(ref("g1"))
  assert.ok(await until(() => sent().some(isContent)))
  const release = readGroupChat(ref("g1"))
  assert.ok(await until(() => reqs().some(isHistory)), "history REQ while open")
  const again = readGroupChat(ref("g1")) // two screens on the same chat
  release()
  await sleep(60)
  assert.ok(reqs().some(isHistory), "still open for the other screen")
  again()
  assert.ok(await until(() => !reqs().some(isHistory)), "closed with the last screen")
  assert.ok(await until(() => reqs().some(isLive)), "the background chat stays live (in the relay's one live REQ)")
})

check("a dead group relay is parked after parkAfter dials, and the tab coming back dials it once more", async () => {
  R.group(URL1, "g1")
  signIn()
  await joinGroup(ref("g1"))
  assert.ok(await until(() => getGroups().relay(URL1).state === "connected"))
  R.kill(URL1)
  const opens = () => log.filter(e => e[0] === "OPEN" && e[1] === URL1).length
  const before = opens()
  await sleep(1500)
  const parked = opens()
  assert.ok(parked - before <= groupTimings.parkAfter + 1, `dials stop: ${parked - before}`)
  await sleep(800)
  assert.equal(opens(), parked, "no more dials while parked")
  assert.equal(getGroups().relay(URL1).state, "down")
  startGroups(lastCtx) // the same path as the tab coming back (open, now)
  R.revive(URL1)
  globalThis.dispatchEvent?.(new Event("online"))
  const release = readGroupChat(ref("g1")) // opening the chat dials a parked relay
  assert.ok(await until(() => getGroups().relay(URL1).state === "connected", 3000), "back once asked")
  release()
})
