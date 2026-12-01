// Calls W1: Settings › Calls (Logen 2026-12-01): ring time and stale cut-off are settings, NIP-AC's 60 s / 20 s by default.
import test from "node:test"
import assert from "node:assert/strict"
import { ringSeconds, staleSeconds, setRingSeconds, setStaleSeconds, callSettings, RING_DEFAULT, STALE_DEFAULT } from "../src/net/calls/call-settings.js"

const mem = () => { const m = new Map(); return { getItem: k => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }

test("defaults are NIP-AC's: ring 60 s, ignore signals older than 20 s", () => {
  const s = mem()
  assert.equal(RING_DEFAULT, 60); assert.equal(STALE_DEFAULT, 20)
  assert.deepEqual(callSettings(s), { ringSeconds: 60, staleSeconds: 20 })
})

test("a choice is kept; one out of range goes back to the default", () => {
  const s = mem()
  assert.equal(setRingSeconds(30, s), 30); assert.equal(setStaleSeconds(45, s), 45)
  assert.deepEqual(callSettings(s), { ringSeconds: 30, staleSeconds: 45 })
  assert.equal(setRingSeconds(5, s), 60); assert.equal(setStaleSeconds(9999, s), 20)
  s.setItem("nv-call-ring-s", "nonsense"); assert.equal(ringSeconds(s), 60)
  assert.equal(staleSeconds({ getItem: () => { throw new Error("blocked") } }), 20)
})
