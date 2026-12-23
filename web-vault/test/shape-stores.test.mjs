// The two stores of picture shapes in one browser: a post's own (net/media-shapes.js) and the Media grid's
// (net/media-mosaic.js). Neither may touch the other's, and signing out or removing an account clears both for good.
import test from "node:test"
import assert from "node:assert/strict"
import { SHAPES_KEY, mediaShapes, readShapes, shapeStore } from "../src/net/media-shapes.js"
import { GRID_SHAPES_KEY, _resetShapes, flush, gridShapesChanged, learnShape, shapesNow } from "../src/net/media-mosaic.js"
import { forgetThisBrowser } from "../src/haven/vault.js"
import { removeAccount } from "../src/signer/accounts.js"
import { rememberAccount, saveSession } from "../src/session.js"

const ME = "a".repeat(64), OTHER = "b".repeat(64), H = n => n.toString(16).padStart(64, "0"), link = n => `https://a.example/${n}.jpg`
const disk = () => { const m = new Map(); return { m, get length() { return m.size }, key: i => [...m.keys()][i] ?? null, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const idb = { deleteDatabase() { const r = {}; setTimeout(() => r.onsuccess?.()); return r } }
const wait = ms => new Promise(r => setTimeout(r, ms))
const signedIn = (pk = ME) => { _resetShapes(); const s = disk(); saveSession({ method: "nip07", pubkey: pk }, s); return s }

test("a post's shapes and the grid's keep out of each other's way, whichever saves last", async () => {
  const s = signedIn(), feed = shapeStore({ storage: () => s, saveMs: 1 })
  assert.notEqual(SHAPES_KEY, GRID_SHAPES_KEY)
  for (let i = 0; i < 100; i++) learnShape(H(i), 4, 3, s)
  flush(s)
  for (let i = 0; i < 300; i++) feed.set(link(i), 3, 2)
  await wait(20)
  assert.equal(shapesNow(s).size, 100); assert.equal(readShapes(s.getItem(SHAPES_KEY)).size, 300)
  learnShape(H(100), 4, 3, s); flush(s); feed.set(link(300), 3, 2); await wait(20)
  assert.equal(shapesNow(s).size, 101); assert.equal(readShapes(s.getItem(SHAPES_KEY)).size, 301)
})

test("the grid's waiting save isn't written after a sign-out in another tab, or as someone else", () => {
  let s = signedIn(); learnShape(H(1), 4, 3, s); s.removeItem("nv-session"); flush(s)
  assert.equal(s.getItem(GRID_SHAPES_KEY), null)
  s = signedIn(); learnShape(H(1), 4, 3, s); saveSession({ method: "nip07", pubkey: OTHER }, s)
  learnShape(H(2), 4, 3, s); flush(s)
  assert.deepEqual([...shapesNow(s).keys()], [H(2)], "the next account's grid starts without the last one's")
  // Out there and in again before this tab reloads: nothing seen here is kept.
  s = signedIn(); learnShape(H(1), 4, 3, s); s.removeItem("nv-session"); gridShapesChanged({ key: "nv-session" }, s)
  saveSession({ method: "nip07", pubkey: ME }, s); learnShape(H(2), 4, 3, s); flush(s)
  assert.equal(s.getItem(GRID_SHAPES_KEY), null)
  s = signedIn(); learnShape(H(1), 4, 3, s); gridShapesChanged({ key: GRID_SHAPES_KEY, newValue: null }, s); flush(s)
  assert.equal(s.getItem(GRID_SHAPES_KEY), null, "another tab forgot them")
})

test("Remove account clears both, with saves waiting; the account still in use goes on learning", async () => {
  const s = signedIn(); globalThis.localStorage = s
  rememberAccount({ method: "nip07", pubkey: OTHER }, s)
  learnShape(H(1), 4, 3, s); flush(s); learnShape(H(2), 4, 3, s); mediaShapes.set(link(1), 4, 3)
  await removeAccount({ account: { method: "nip07", pubkey: OTHER }, pool: {}, storage: s, idb, session: disk() })
  flush(s); await wait(2100)
  assert.equal(s.getItem(GRID_SHAPES_KEY), null); assert.equal(s.getItem(SHAPES_KEY), null)
  learnShape(H(3), 4, 3, s); flush(s); assert.equal(shapesNow(s).size, 1)
})

test("signing out with both saves waiting: neither comes back, nor a picture that lands after", async () => {
  const s = signedIn(); globalThis.localStorage = s
  learnShape(H(1), 4, 3, s); flush(s); learnShape(H(2), 4, 3, s); mediaShapes.set(link(1), 4, 3)
  const out = forgetThisBrowser({ vault: null, pubkey: ME, storage: s, idb, session: disk(), sw: {} })
  learnShape(H(3), 4, 3, s); mediaShapes.set(link(2), 4, 3)
  await out
  saveSession({ method: "nip07", pubkey: ME }, s) // in again before the page is loaded again
  learnShape(H(4), 4, 3, s)
  await wait(2100) // past both timers
  assert.equal(s.getItem(GRID_SHAPES_KEY), null); assert.equal(s.getItem(SHAPES_KEY), null)
  assert.equal(shapesNow(s).size, 0)
  delete globalThis.localStorage
})
