// A group message with an old date that arrives live while a page of stored ones is still coming (before EOSE), or before
// the first scroll up, must not decide where the next older page starts: everything between would be skipped.
// In-memory NIP-29 relay, throwaway keys, nothing leaves the process.
import "./support/no-network.mjs"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import { getGroups, groupNet, groupTimings, joinGroup, readGroupChat, resetGroups, startGroups } from "../src/net/groups.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { OLDER_PAGE, groupOlder, loadOlderInGroup } from "../src/net/group-older.js"
import { nip29Relays } from "./nip29-fake-relay.mjs"

const mem = new Map()
Object.defineProperty(globalThis, "localStorage", { configurable: true, value: { getItem: k => mem.get(k) ?? null, setItem: (k, v) => mem.set(k, String(v)), removeItem: k => mem.delete(k) } })
const realWS = pool._WebSocket
after(() => { pool._WebSocket = realWS; resetGroups(); pool.destroy() })

const RELAY_SK = generateSecretKey(), A = generateSecretKey(), B = generateSecretKey(), URL1 = "wss://groups.test", N = 2000, DAYS2 = 2 * 86400
const now = Math.floor(Date.now() / 1000), START = now - N * 30 // one every 30 s: 2,000 in under 17 hours
const say = at => finalizeEvent({ kind: 9, created_at: at, content: "m", tags: [["h", "g1"]] }, B)
const STORED = Array.from({ length: N }, (_, i) => say(START + (N - i) * 30)) // newest first, as a relay sends them
const until = async (f, ms = 8000) => { for (let i = 0; i * 10 < ms && !f(); i++) await new Promise(r => setTimeout(r, 10)); return f() }

/** Opens the chat and scrolls to its start. `page`: 0 is the first 200, 1 and up the older ones. `place`: how many of
 *  its stored messages go out before the `size` live ones; "eosed": right after its EOSE. -> { missing, live, done, pages } */
async function read({ page = -1, place = 0, size = 1 } = {}) {
  resetGroups(); resetRelayAuth(); mem.clear()
  for (const r of [...pool.relays.values()]) r.close()
  pool.relays.clear()
  const R = nip29Relays({ log: [], relaySk: RELAY_SK }), late = Array.from({ length: size }, (_, i) => say(now - DAYS2 - i))
  let nth = -1
  class Sock extends R.Sock {
    send(raw) {
      const [t, id, f] = JSON.parse(raw)
      if (t === "REQ" && f.kinds?.[0] === 9 && (f.until != null || f.limit === 200) && f.since == null) { nth++; this.page = { id, nth, sent: 0 } }
      super.send(raw)
    }
    reply(m) {
      const p = this.page, mine = p && p.nth === page && m[1] === p.id
      const go = () => { p.over = true; for (const ev of late) { R.stateOf(URL1).events.push(ev); super.reply(["EVENT", p.id, ev]) } }
      if (mine && !p.over && place !== "eosed" && (m[0] === "EOSE" || p.sent === place)) go()
      if (mine && m[0] === "EVENT") p.sent++
      super.reply(m)
      if (mine && !p.over && m[0] === "EOSE") go()
    }
  }
  pool._WebSocket = Sock
  Object.assign(groupTimings, { send: 600, join: 900, connect: 300, backoffMax: 40, nip11: 200, parkAfter: 5, markSave: 20 })
  groupNet.fetch = async () => ({ json: async () => ({ pubkey: getPublicKey(RELAY_SK) }) })
  R.group(URL1, "g1", { limits: true, members: [getPublicKey(B)] })
  R.stateOf(URL1).events.push(...STORED)
  const session = { method: "nip07", pubkey: getPublicKey(A) }, signer = { signEvent: async t => finalizeEvent(t, A) }
  setRelayAuth({ session, signer })
  startGroups({ session, signer, account: null, vault: null })
  const ref = groupRef(URL1, "g1").ref, g = () => getGroups().groups.get(groupKey(ref))
  await joinGroup(ref)
  const close = readGroupChat(ref)
  assert.ok(await until(() => g()?.messages.length >= 200))
  if (page === 0) assert.ok(await until(() => g().messages.some(m => m.id === late[0].id)))
  let pages = 0
  while (pages < 40 && !groupOlder(ref).done) { await loadOlderInGroup(ref); if (!groupOlder(ref).busy) pages++; await new Promise(r => setTimeout(r)) }
  const got = new Set(g().messages.map(m => m.id)), { done } = groupOlder(ref)
  close()
  return { missing: STORED.filter(e => !got.has(e.id)).length, live: late.filter(e => got.has(e.id)).length, done, pages }
}
const all = (r, size = 1) => { assert.equal(r.missing, 0, `${r.missing} of ${N} skipped`); assert.equal(r.live, size); assert.equal(r.done, true) }

test("2,000 messages and none live: all of them come, and it ends", async () => {
  const r = await read({ size: 0 })
  all(r, 0); assert.ok(r.pages <= Math.ceil(N / (OLDER_PAGE * 0.85)), `${r.pages} pages`)
})
for (const page of [0, 1, 4]) {
  const full = page ? OLDER_PAGE : 200, name = page ? `older page ${page}` : "the first 200"
  for (const [where, place] of [["at the start", 0], ["halfway", full / 2], ["before the last", full - 1], ["right before EOSE", full], ["right after EOSE", "eosed"]])
    test(`one with an old date live in ${name}, ${where}: nothing is skipped`, async () => all(await read({ page, place })))
}
for (const page of [0, 1]) test(`eight live ones in ${page ? "an older page" : "the first 200"}: nothing is skipped`, async () => all(await read({ page, place: 60, size: 8 }), 8))
