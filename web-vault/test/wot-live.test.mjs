// The live lens (net/wot-live.js): a round's asking, showing, keeping and stopping. No network: relays and HiveTalk are
// played here. Made-up keys.
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
import { createWotLive, liveKey } from "../src/net/wot-live.js"
import { accountKeys } from "../src/haven/vault.js"
import { person, signAs } from "./live-people.mjs"

const NOW = 1_900_000_000, ME = "1".repeat(64), A = person("a"), B = person("b")
// A failed test stops its lens too, so its timer never keeps the run going.
const stops = []
afterEach(() => { for (const stop of stops.splice(0)) stop() })
const wait = ms => new Promise(r => setTimeout(r, ms))
const ev = (pubkey, d, o = {}) => signAs(pubkey, { at: o.at ?? NOW - 30, tags: [["d", d], ["status", o.status ?? "live"]] })
const store = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, v), key: i => [...m.keys()][i], get length() { return m.size } } }
/** `relays`: url -> { events, ok, ms }; `hive`: path -> JSON or null */
function lens({ relays = {}, hive = {}, storage = store(), signedIn = () => true, refreshMs = 60_000, doc } = {}) {
  const asked = [], live = createWotLive({ storage, signedIn, refreshMs, burstMs: 1, clock: () => NOW, doc,
    ask: async (url, filters, on) => {
      asked.push([url, filters])
      const r = relays[url] ?? { ok: true }
      await wait(r.ms ?? 0)
      if (filters[0].kinds[0] === 30311) for (const e of r.events ?? []) on(e)
      return r.ok ?? true
    },
    json: async url => { asked.push([url]); return hive[url.split("/api/")[1]] ?? null } })
  const start = live.start
  live.start = () => { const stop = start(); stops.push(stop); return stop }
  return { live, asked, storage }
}
const base = { account: ME, relays: ["wss://r.example"], web: new Set([ME, A, B]), blocked: new Set() }
const titles = l => l.get().sessions.map(s => s.id)

test("each answer shows as it comes: a slow relay and a silent HiveTalk hold nothing back", async () => {
  const { live } = lens({ relays: { "wss://r.example": { events: [ev(A, "x")] }, "wss://relay.zap.stream": { ms: 400 } } })
  live.set(base); const stop = live.start()
  await wait(200) // the first signature check in a run is slow
  assert.deepEqual(titles(live), [`30311:${A}:x`])
  assert.equal(live.get().looked, false, "still checking")
  await wait(400)
  assert.equal(live.get().looked, true); stop()
})

test("nobody live: it says so only once it has looked", async () => {
  const { live } = lens(); live.set(base); const stop = live.start()
  assert.equal(live.get().looked, false)
  await wait(20); assert.deepEqual([live.get().looked, titles(live)], [true, []]); stop()
})

test("rooms: the people HiveTalk lists, by prefix, after the streams", async () => {
  const { live } = lens({ relays: { "wss://r.example": { events: [ev(A, "x")] } }, hive: { "list-rooms": [{ name: "Cafe one" }], "list-users?roomName=Cafe%20one": [{ identity: B.slice(0, 8) }] } })
  live.set(base); const stop = live.start(); await wait(30)
  assert.deepEqual(titles(live), [`30311:${A}:x`, "hive:Cafe one"])
  assert.deepEqual(live.get().sessions[1].members, [B]); stop()
})

test("blocking takes a session away at once, and so does a web without them", async () => {
  const { live } = lens({ relays: { "wss://r.example": { events: [ev(A, "x"), ev(B, "y")] } } })
  live.set(base); const stop = live.start(); await wait(20)
  assert.equal(titles(live).length, 2)
  live.set({ ...base, blocked: new Set([A]) }); assert.deepEqual(titles(live), [`30311:${B}:y`])
  live.set({ ...base, web: new Set([ME]) }); assert.deepEqual(titles(live), [])
  live.set(base); assert.equal(titles(live).length, 2, "a web that grows shows them with no new asking"); stop()
})

test("kept per account under a name sign-out wipes, shown at once next time, never for a signed-out account", async () => {
  const storage = store(), first = lens({ storage, relays: { "wss://r.example": { events: [ev(A, "x")] } } })
  first.live.set(base); first.live.start()(); const stop = first.live.start(); await wait(20); stop()
  assert.deepEqual(accountKeys(ME, storage), [liveKey(ME)])
  const next = lens({ storage, relays: { "wss://r.example": { ms: 500 } } })
  next.live.set(base); const stop2 = next.live.start()
  assert.deepEqual(titles(next.live), [`30311:${A}:x`]); stop2()
  next.live.set({ ...base, account: B }); assert.deepEqual(titles(next.live), [], "another account starts empty")
  const out = store(), gone = lens({ storage: out, signedIn: () => false }); gone.live.set(base); const stop3 = gone.live.start(); await wait(20); stop3()
  assert.equal(out.length, 0)
})

test("stopped, a late answer changes nothing", async () => {
  const { live, storage } = lens({ relays: { "wss://r.example": { ms: 20, events: [ev(A, "x")] } } })
  live.set(base); live.start()(); await wait(50)
  assert.deepEqual([titles(live), storage.length, live.get().looked], [[], 0, false])
})

test("the next round asks for known streams by name; a hidden page waits until it is back", async () => {
  let back; const doc = { visibilityState: "visible", addEventListener: (_, f) => { back = f }, removeEventListener() {} }
  const { live, asked } = lens({ refreshMs: 15, doc, relays: { "wss://r.example": { events: [ev(A, "x")] } } })
  live.set(base); const stop = live.start(); await wait(10)
  doc.visibilityState = "hidden"; const n = asked.length; await wait(40)
  assert.equal(asked.length, n, "hidden: nothing asked")
  doc.visibilityState = "visible"; back(); await wait(5)
  assert.deepEqual(asked[n][1][1], { kinds: [30311], authors: [A], "#d": ["x"] }); stop()
})

test("new relays ask again; the same ones don't", async () => {
  const { live, asked } = lens(); live.set(base); const stop = live.start(); await wait(10)
  const n = asked.length; live.set({ ...base, web: new Set([ME, A]) }); await wait(5); assert.equal(asked.length, n)
  live.set({ ...base, relays: ["wss://other.example"] }); await wait(5); assert.ok(asked.slice(n).some(([u]) => u === "wss://other.example")); stop()
})
