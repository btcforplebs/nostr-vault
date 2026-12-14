// The FIPS Node bindings read dials the finder relays only while the mesh runs: nothing on mount (the web app's
// Devices page, /relay/ with Stop mesh kept), opened on Start mesh, closed on Stop mesh, on a failed start and by
// the panel's close() (Tod 2026-12-14, before the 3.5 web deploy).
import { test, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { mountFipsPanel, MESH_OFF_ITEM } from "../src/fips/panel.js"
import { watchNodeBindings } from "../src/fips/node-bindings.js"

let els, store, watches
const el = () => ({ value: "", textContent: "", onclick: null })
const storage = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, String(v)), removeItem: k => store.delete(k) }
const owners = new Set(["a".repeat(64)])
const watchBindings = ({ owners }) => { const w = { closed: 0, allowed: () => owners, close() { w.closed++ } }; watches.push(w); return w }
const okRelay = async () => ({ status: { npub: "npub1test" }, stop: async () => {} })
const mount = (opts = {}) => mountFipsPanel({ haven: {}, owners, log: () => {}, storage, startRelay: okRelay, watchBindings, ...opts })
const tick = () => new Promise(r => setTimeout(r, 0))

beforeEach(() => {
  els = new Map(["fipsOwners", "fipsSave", "fipsStart", "fipsStatus", "sfips"].map(id => [id, el()]))
  globalThis.document = { getElementById: id => els.get(id) ?? null }
  store = new Map(); watches = []
})

test("mounting the panel dials nothing; Start mesh opens the read, Stop mesh closes it", async () => {
  mount()
  await tick()
  assert.equal(watches.length, 0, "no read before Start mesh")
  await els.get("fipsStart").onclick()
  assert.equal(watches.length, 1)
  assert.equal(watches[0].closed, 0)
  await els.get("fipsStart").onclick() // Stop mesh
  assert.equal(watches[0].closed, 1)
  await els.get("fipsStart").onclick() // Start again: a fresh read
  assert.equal(watches.length, 2)
})

test("/relay/ with Stop mesh kept: autoStart mounts without a read", async () => {
  store.set(MESH_OFF_ITEM, "1")
  const win = { document: { addEventListener() {} }, addEventListener() {} }
  mount({ autoStart: true, win })
  await tick()
  assert.equal(watches.length, 0)
})

test("a failed start and the panel's close() both close the read", async () => {
  mount({ startRelay: async () => { throw new Error("no seed") } })
  await els.get("fipsStart").onclick()
  assert.equal(watches.length, 1)
  assert.equal(watches[0].closed, 1, "closed after the failed start")
  const panel = mount()
  await els.get("fipsStart").onclick()
  panel.close(); panel.close()
  assert.equal(watches[1].closed, 1, "close() on unmount, once")
})

test("watchNodeBindings: no owners dials nothing; close() more than once closes the subscription once", () => {
  let subs = 0, closes = 0
  const pool = { subscribeMany: () => { subs++; return { close: () => closes++ } } }
  watchNodeBindings({ owners: new Set(), pool }).close()
  assert.equal(subs, 0)
  const w = watchNodeBindings({ owners, pool })
  w.close(); w.close()
  assert.deepEqual([subs, closes], [1, 1])
})
