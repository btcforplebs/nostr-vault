// /relay/ and /vault/ share one origin, so one localStorage: each page's keys live under its own prefix.
import { test } from "node:test"
import assert from "node:assert/strict"
import { RELAY_NS, VAULT_NS, pageStorage, migrateRelayKeys } from "../src/page-storage.js"
import { forgetMeshData, MESH_ITEMS, MESH_KEYRING_DB } from "../src/old-mesh-data.js"

function memStorage() {
  const m = new Map()
  return { m, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) }
}

test("the relay page's old unprefixed keys move under its prefix once, and a moved key is never overwritten", () => {
  const s = memStorage()
  s.setItem("sk", "c".repeat(64))
  s.setItem("seq", "7")
  s.setItem("nv-device-sk", "vault's") // the vault's: not the relay's to take
  migrateRelayKeys(s)
  assert.deepEqual(Object.fromEntries(s.m), { "nv-relay:sk": "c".repeat(64), "nv-relay:seq": "7", "nv-device-sk": "vault's" })
  // An old tab writing the unprefixed key again doesn't replace the moved one.
  s.setItem("sk", "d".repeat(64))
  migrateRelayKeys(s)
  assert.equal(s.getItem("nv-relay:sk"), "c".repeat(64))
  assert.equal(s.getItem("sk"), null)
})

test("each page's keys are its own", () => {
  const s = memStorage()
  pageStorage(s, RELAY_NS).setItem("sk", "1")
  pageStorage(s, VAULT_NS).setItem("sk", "2")
  assert.deepEqual(Object.fromEntries(s.m), { "nv-relay:sk": "1", "nv-vault:sk": "2" })
})

test("the old browser mesh's keys are deleted from both pages, and nothing else", () => {
  const s = memStorage()
  for (const k of MESH_ITEMS) for (const ns of ["", RELAY_NS, VAULT_NS]) s.setItem(ns + k, "x")
  s.setItem("nv:fips-photos", "off")
  s.setItem("nv-relay:sk", "kept")
  s.setItem("nv-vault:device", "kept")
  const deleted = []
  forgetMeshData(s, { deleteDatabase: name => deleted.push(name) })
  assert.deepEqual(Object.fromEntries(s.m), { "nv-relay:sk": "kept", "nv-vault:device": "kept" })
  assert.deepEqual(deleted, [MESH_KEYRING_DB])
  forgetMeshData(undefined, undefined) // no storage (a test, a locked-down browser): nothing throws
})
