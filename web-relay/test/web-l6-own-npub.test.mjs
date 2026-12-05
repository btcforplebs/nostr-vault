// The /relay/ page took the signed-in owner's own npub as a vault mesh address (Web-L6, bug+perf board 12-05):
// main.js called loadOwners and mountFipsPanel without `account`, so owners.js's ACCOUNT_NOT_MESH check never ran
// there. main.js now reads the proven account once at boot and passes it to both. Throwaway keys only.
import { test } from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { npubEncode } from "nostr-tools/nip19"
import { loadOwners, ACCOUNT_NOT_MESH } from "../src/fips/owners.js"
import { loadOwnerAccount, saveOwnerAccount, proofTemplate } from "../src/fips/owner-proof.js"
import { mountFipsPanel } from "../src/fips/panel.js"

const main = fs.readFileSync(new URL("../main.js", import.meta.url), "utf8")
const call = name => main.match(new RegExp(`${name}\\(\\{([^}]*)\\}\\)`))?.[1] ?? ""

test("main.js hands the proven account to loadOwners and to the FIPS panel", () => {
  assert.match(main, /const account = loadOwnerAccount\(LS, \{ bind: pk, log \}\)/)
  assert.match(call("loadOwners"), /\baccount\b/, "loadOwners gets the account")
  assert.match(call("mountFipsPanel"), /\baccount\b/, "mountFipsPanel gets the account")
})

// What those calls do with it, through the real modules: a page key, an account proven for it, then its npub typed.
const store = new Map()
const storage = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, String(v)), removeItem: k => store.delete(k) }
const pageSk = generateSecretKey(), bind = getPublicKey(pageSk)
const accountSk = generateSecretKey(), me = getPublicKey(accountSk)
saveOwnerAccount(finalizeEvent(proofTemplate(bind), accountSk), storage, { bind })

test("own npub typed in the Relay page's vault box is refused, and nothing is saved", () => {
  const account = loadOwnerAccount(storage, { bind })
  assert.equal(account, me)
  const els = new Map(["fipsOwners", "fipsSave", "fipsStart", "fipsStatus", "sfips"].map(id => [id, { value: "", textContent: "", onclick: null }]))
  globalThis.document = { getElementById: id => els.get(id) ?? null }
  mountFipsPanel({ haven: undefined, owners: new Set(), log: () => {}, account, storage, bind, win: { document: { addEventListener() {} }, addEventListener() {} } })
  els.get("fipsOwners").value = npubEncode(me)
  els.get("fipsSave").onclick()
  assert.equal(els.get("fipsStatus").textContent, `Error: ${ACCOUNT_NOT_MESH}`)
  assert.equal(store.get("fips-owners"), undefined)
})

test("own key already saved as a vault is dropped at load", () => {
  store.set("fips-owners", me)
  globalThis.location = { hash: "", pathname: "/relay/" }
  assert.deepEqual([...loadOwners({ storage, account: loadOwnerAccount(storage, { bind }), log: () => {} })], [])
})
