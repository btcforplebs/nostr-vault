// The browser mesh is gone (fips-ts, removed 2026-12-18). What it left in this origin's storage is deleted on load:
// the mesh secret key (and the IndexedDB key that sealed it), the paired vaults, the owner account proof and the
// mesh switches. /relay/ and /vault/ share the origin, so both prefixes and the keys from before them go.
import { RELAY_NS, VAULT_NS } from "./page-storage.js"

export const MESH_ITEMS = [
  "fips-relay-key", "fips-owners", "fips-owner-meta", "fips-paired", "fips-mesh-off",
  "fips-owner-account", "fips-owner-account-proof", "fips-photo-vaults",
]
export const MESH_KEYRING_DB = "nv-mesh-keyring"
const LOOSE = ["nv:fips-photos"]

/** Removes every mesh key from `storage` and deletes the keyring database. Safe to call on every load. */
export function forgetMeshData(storage = globalThis.localStorage, idb = globalThis.indexedDB) {
  try {
    for (const k of MESH_ITEMS) for (const ns of ["", RELAY_NS, VAULT_NS]) storage?.removeItem(ns + k)
    for (const k of LOOSE) storage?.removeItem(k)
  } catch {}
  try { idb?.deleteDatabase?.(MESH_KEYRING_DB) } catch {}
}
