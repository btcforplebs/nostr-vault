// Opening a built-in wallet made on another device (W2), the iPhone's CashuVaultSync.restore rules: fail closed, never
// "no wallet" from silence, a 17375 the signer can't open stops with nothing written. Fakes only, no mint.
import test from "node:test"
import assert from "node:assert/strict"
import { canOpen, readVaultWallet, restoreWallet, RESTORE_LINES } from "../src/net/cashu/restore.js"

const me = "a".repeat(64), other = "b".repeat(64)
const ev = (kind, id, { pubkey = me, created_at = 1, tags = [] } = {}) => ({ id, pubkey, kind, created_at, tags, content: `sealed:${id}`, sig: "s" })

function fakeVault(events = [], { down = false } = {}) {
  const asked = []
  return { asked, async query(filters) {
    asked.push(filters)
    if (down) throw new Error("down")
    const f = filters[0]
    return events.filter(e => f.kinds.includes(e.kind) && (!f["#k"] || e.tags.some(t => t[0] === "k" && f["#k"].includes(t[1]))))
  } }
}
function fakeEngine({ key = false, fail } = {}) {
  const calls = []
  return { calls, async call(method, args) {
    calls.push([method, args])
    if (method === "wallet_pubkey") return { has_key: key }
    if (method === "restore") {
      if (fail) throw Object.assign(new Error(fail), { code: fail })
      key = !!args.restore.wallet
      return { wallet_found: !!args.restore.wallet, mints: ["https://mint.test"], added: 1000, deleted: 0, quotes: 0 }
    }
    throw new Error(method)
  } }
}
const signer = (refuse = []) => ({ crypto: { decrypt: async (_p, c) => {
  if (refuse.some(id => c === `sealed:${id}`)) throw new Error("no")
  return `plain:${c}`
} } })
const restores = engine => engine.calls.filter(([m]) => m === "restore")

test("a wallet on the Vault is opened: 17375 + 7375s + deletions, each sealed one opened by the signer", async () => {
  const vault = fakeVault([
    ev(17375, "w1", { created_at: 1 }), ev(17375, "w2", { created_at: 2 }), ev(7375, "t1"), ev(7375, "t2"),
    ev(7374, "q1"), ev(7375, "x", { pubkey: other }), ev(5, "d1", { tags: [["k", "7375"], ["e", "t0"]] }),
  ])
  const engine = fakeEngine()
  const r = await restoreWallet({ me, engine, vault, signer: signer(["t2"]) })
  assert.equal(r.outcome, "restored")
  assert.equal(r.report.added, 1000)
  assert.equal(r.report.unopened, 1) // t2 left out: merging less never loses a proof
  const [[, { restore }]] = restores(engine)
  assert.equal(restore.account, me)
  assert.equal(restore.wallet.event.id, "w2") // the newest 17375
  assert.equal(restore.wallet.plaintext, "plain:sealed:w2")
  assert.deepEqual(restore.tokens.map(t => t.event.id), ["t1"]) // another author's 7375 never goes in
  assert.deepEqual(restore.quotes.map(q => q.event.id), ["q1"])
  assert.deepEqual(restore.deletions.map(d => d.id), ["d1"])
  assert.deepEqual(vault.asked[1][0]["#k"], ["7375", "7374"])
})

test("restore fails closed: no answer, no wallet, a signer that can't open it", async () => {
  assert.deepEqual(await restoreWallet({ me, engine: fakeEngine(), vault: fakeVault([], { down: true }), signer: signer() }), { outcome: "cantReachVault" })
  assert.deepEqual(await restoreWallet({ me, engine: fakeEngine(), vault: fakeVault([]), signer: signer() }), { outcome: "noWallet" })
  const held = [ev(17375, "w"), ev(7375, "t")]
  for (const s of [{ readOnly: true, crypto: { decrypt: async () => "x" } }, { crypto: {} }, null]) {
    const engine = fakeEngine()
    assert.deepEqual(await restoreWallet({ me, engine, vault: fakeVault(held), signer: s }), { outcome: "cantOpen", line: RESTORE_LINES.signerCant })
    assert.equal(restores(engine).length, 0)
  }
  assert.equal(canOpen(signer()), true)
})

test("a 17375 the signer won't open stops with nothing written; an extension's own line is kept", async () => {
  const vault = fakeVault([ev(17375, "w"), ev(7375, "t")])
  const engine = fakeEngine()
  assert.deepEqual(await restoreWallet({ me, engine, vault, signer: signer(["w"]) }), { outcome: "cantOpen", line: RESTORE_LINES.cantOpen })
  const noNip44 = { crypto: { decrypt: async () => { throw Object.assign(new Error("Your extension doesn't offer NIP44 decryption, which this needs."), { fixed: true }) } } }
  const r = await restoreWallet({ me, engine, vault, signer: noNip44 })
  assert.match(r.line, /NIP44/)
  assert.equal(restores(engine).length, 0)
})

test("the engine's refusals keep their meaning; an account switch writes nothing", async () => {
  const vault = fakeVault([ev(17375, "w")])
  assert.deepEqual(await restoreWallet({ me, engine: fakeEngine({ fail: "key_conflict" }), vault, signer: signer() }), { outcome: "keyConflict", line: RESTORE_LINES.keyConflict })
  assert.deepEqual(await restoreWallet({ me, engine: fakeEngine({ fail: "bad_event" }), vault, signer: signer() }), { outcome: "cantOpen", line: RESTORE_LINES.badEvent })
  assert.equal((await restoreWallet({ me, engine: fakeEngine({ fail: "error" }), vault, signer: signer() })).outcome, "failed")
  const engine = fakeEngine()
  assert.deepEqual(await restoreWallet({ me, engine, vault, signer: signer(), held: () => false }), { outcome: "idle" })
  assert.equal(restores(engine).length, 0)
})

test("readVaultWallet: null when the Vault doesn't answer, never an empty wallet", async () => {
  assert.equal(await readVaultWallet(fakeVault([], { down: true }), me), null)
  assert.equal(await readVaultWallet({ query: async () => "junk" }, me), null)
})

import { needsRestore, unopenedOnVault } from "../src/net/cashu/restore.js"
import { loadSeen, markSeen } from "../src/net/cashu/seen.js"

const memStorage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), m } }

test("a restore that left a 7375 unopened asks again next time, even with the key here (Tron on #3552)", async () => {
  const storage = memStorage()
  const vault = fakeVault([ev(17375, "w"), ev(7375, "t1"), ev(7375, "t2")])
  const engine = fakeEngine()
  const first = await restoreWallet({ me, engine, vault, signer: signer(["t2"]) }) // one prompt refused
  assert.equal(first.report.unopened, 1)
  markSeen(me, first.opened, { onVault: first.onVault, storage })
  const read = await readVaultWallet(vault, me)
  assert.equal(unopenedOnVault(read, loadSeen(me, storage)), 1)
  assert.equal(needsRestore({ read, hasKey: true, seen: loadSeen(me, storage) }), true) // the next refresh restores again
  const again = await restoreWallet({ me, engine, vault, signer: signer(), read })
  assert.equal(again.report.unopened, 0)
  markSeen(me, again.opened, { onVault: again.onVault, storage })
  assert.equal(needsRestore({ read, hasKey: true, seen: loadSeen(me, storage) }), false) // settled: no more prompts
  assert.equal(restores(engine).length, 2)
})

test("a newer backup's 7375s ask for a restore; this browser's own sent events never do; no key always does", async () => {
  const storage = memStorage()
  markSeen(me, ["w", "t1", "mine"], { storage })
  const read = await readVaultWallet(fakeVault([ev(17375, "w"), ev(7375, "t1"), ev(7375, "mine"), ev(7375, "imported")]), me)
  assert.equal(unopenedOnVault(read, loadSeen(me, storage)), 1)
  markSeen(me, ["imported"], { storage })
  assert.equal(needsRestore({ read, hasKey: true, seen: loadSeen(me, storage) }), false)
  assert.equal(needsRestore({ read, hasKey: false, seen: loadSeen(me, storage) }), true)
  assert.equal(needsRestore({ read: await readVaultWallet(fakeVault([]), me), hasKey: true, seen: new Set() }), false)
  markSeen(me, [], { onVault: new Set(["w"]), storage }) // pruned to what the Vault holds
  assert.deepEqual([...loadSeen(me, storage)], ["w"])
})
