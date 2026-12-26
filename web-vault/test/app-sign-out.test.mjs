// Deleting a key the Linux app keeps: the app asks before anything stops, and a no changes nothing.
// Sign out, Remove Account and Reset Everything, against the stand-in app.
import "./support/no-network.mjs"
import "./support/screen.mjs"
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { standInApp } from "./support/app-signer.mjs"
import { appHello, setAppChannel } from "../src/signer/app-channel.js"
import { appSigner } from "../src/signer/app.js"
import { retrySignOut, signOut } from "../src/signer/sign-out.js"
import { loadAccounts, loadSession, rememberAccount, saveSession } from "../src/session.js"
const { removeAccount } = await import("../src/signer/accounts.js")
const { resetEverything } = await import("../src/net/reset-all.js")
const { forgetThisBrowser } = await import("../src/haven/vault.js")

const storage = () => { const m = new Map(); return { m, get length() { return m.size }, key: i => [...m.keys()][i] ?? null, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const [a, b, c] = [1, 2, 3].map(() => generateSecretKey()), [A, B, C] = [a, b, c].map(getPublicKey)
afterEach(() => setAppChannel(null))

/** The page as main.jsx hands it over: A signed in with the app, B too, C with an extension. */
function page({ keys = [a, b], says, active = { method: "app", pubkey: A } } = {}) {
  const app = standInApp({ keys, says }), s = storage(), session = storage(), order = []
  const idb = { deleted: [], deleteDatabase(name) { const req = {}; setTimeout(() => { idb.deleted.push(name); order.push("store"); req.onsuccess?.() }); return req } }
  rememberAccount(active, s); saveSession(active, s); rememberAccount({ method: "app", pubkey: B }, s); rememberAccount({ method: "nip07", pubkey: C }, s)
  s.setItem(`nv-drafts:${A}`, "draft"); s.setItem("nv-log", "[]")
  const p = { app, s, idb, order, logging: true, blockList: true, shown: [], refused: [], restarted: 0 }
  const signer = { ...appSigner(A), close: () => order.push("signer closed") }
  const parts = {
    stop: () => { p.logging = p.blockList = false; order.push("stop") },
    wipe: (all, agreed) => all ? resetEverything({ vault: null, pubkey: A, pool: null, storage: s, idb, session, waitMs: 50, sw: {}, agreed })
      : forgetThisBrowser({ vault: null, pubkey: A, storage: s, idb, session, sw: null }),
    show: x => p.shown.push(x), restart: () => p.restarted++, refuse: m => p.refused.push(m),
  }
  p.signOut = (all = false) => signOut({ all, session: active, signer, accounts: loadAccounts(s) }, parts)
  p.retry = () => retrySignOut(p.shown.at(-1), parts)
  p.remove = (pubkey = B) => removeAccount({ account: loadAccounts(s).find(x => x.pubkey === pubkey), pool: null, storage: s, idb, session })
  p.all = () => JSON.stringify([[...s.m], [...session.m], idb.deleted, [...app.files.keys()], [...app.keyring], p.logging, p.blockList, p.shown, p.restarted, order])
  p.deletes = () => app.asked.filter(q => q.op === "delete").map(q => q.pubkey)
  return p
}
const cancel = { signout: (_, app) => { throw app.no("cancelled") } }

for (const [name, go] of [["sign out", p => p.signOut()], ["Remove Account", p => p.remove()], ["Reset Everything", p => p.signOut(true)]]) {
  test(`Cancel on ${name}: storage, key file, keyring, block list and logging all unchanged`, async () => {
    const p = page({ says: cancel }), before = p.all()
    const r = await go(p)
    assert.equal(p.all(), before)
    assert.deepEqual(p.app.ops(), ["hello", "signout"], "it was asked, and nothing after the no")
    assert.deepEqual(p.refused, [])
    if (name === "Remove Account") assert.equal(r.cancelled, true)
  })

  test(`${name} with an app that doesn't answer: nothing changes, and it says why`, async () => {
    const p = page({ says: { hello: () => new Promise(() => {}) } }), before = p.all()
    const said = await Promise.resolve(go(p)).then(() => p.refused[0], e => e.message)
    assert.equal(p.all(), before)
    assert.match(said, /didn't answer.*nothing was changed/)
  })
}

test("sign out: asked before anything stops, then stop, the key, and this account's data; the others stay", async () => {
  const p = page({ says: { signout: (q, app) => { assert.ok(p.logging && p.blockList); return app.does.signout(q) }, delete: (q, app) => { p.order.push("key"); return app.does.delete(q) } } })
  await p.signOut()
  assert.deepEqual([...new Set(p.order)], ["stop", "signer closed", "key", "store"])
  assert.deepEqual(p.app.asked.find(q => q.op === "signout").pubkeys, [A])
  assert.deepEqual([[...p.app.files.keys()], [...p.app.keyring.keys()]], [[B], [B]])
  assert.equal(loadSession(p.s), null); assert.deepEqual(loadAccounts(p.s).map(x => x.pubkey), [B, C])
  assert.equal(p.restarted, 1)
})

test("Reset Everything asks once, for every account with a key here, before the first goes", async () => {
  const p = page()
  await p.signOut(true)
  const asks = p.app.asked.filter(q => q.op === "signout")
  assert.deepEqual(asks.map(q => q.pubkeys.toSorted()), [[A, B].toSorted()])
  assert.deepEqual(p.deletes().toSorted(), [A, B].toSorted(), "each key deleted once")
  assert.equal(p.app.files.size, 0); assert.equal(p.app.keyring.size, 0); assert.equal(p.s.m.size, 0)
  assert.equal(p.restarted, 1)
})

test("Reset Everything never deletes on its own when the app wasn't asked", async () => {
  const p = page(), before = p.all()
  await assert.rejects(resetEverything({ vault: null, pubkey: A, pool: null, storage: p.s, idb: p.idb, session: storage(), sw: {} }), /wasn't asked/)
  assert.equal(p.all(), before)
})

test("an account that now signs another way is still asked about, so its key isn't left behind", async () => {
  const p = page({ keys: [a, c] })
  await p.remove(C)
  assert.deepEqual(p.app.asked.find(q => q.op === "signout").pubkeys, [C])
  assert.deepEqual([...p.app.files.keys()], [A])
})

for (const [name, go] of [["Remove Account", p => p.remove(C)], ["sign out", p => p.signOut()]]) {
  test(`${name} of an extension account, with an app that answered before and now doesn't: nothing changes, and it says why`, async () => {
    const p = page({ keys: [a, c], active: { method: "nip07", pubkey: C } })
    if (name === "Remove Account") { saveSession({ method: "app", pubkey: A }, p.s) }
    assert.deepEqual((await appHello()).keys.toSorted(), [A, C].toSorted())
    p.app.says.hello = () => new Promise(() => {})
    const before = p.all()
    const said = await Promise.resolve(go(p)).then(() => p.refused[0], e => e.message)
    assert.match(said, /didn't answer.*keeps a key for this account.*nothing was changed/)
    assert.equal(p.all(), before)
    // It answers again: the key is asked about, and goes with the account.
    delete p.app.says.hello
    await go(p)
    assert.deepEqual(p.deletes(), [C])
  })
}

test("an app that never answered this page (one from before keys) holds up nobody else's sign-out", async () => {
  const p = page({ keys: [a], says: { hello: () => new Promise(() => {}) } })
  await p.remove(C)
  assert.deepEqual(loadAccounts(p.s).map(x => x.pubkey), [A, B])
})

test("no key here: no question, and the account goes as before", async () => {
  const p = page({ keys: [a] })
  assert.deepEqual((await p.remove(C)).failed, [])
  assert.deepEqual(p.app.ops(), ["hello"])
  assert.deepEqual(loadAccounts(p.s).map(x => x.pubkey), [A, B])
})

test("a key that couldn't be deleted: nothing else goes, and Try again finishes with the same yes", async () => {
  const p = page({ says: { delete: (_, app) => { throw app.no("internal") } } }), stored = JSON.stringify([...p.s.m])
  await p.signOut()
  const last = p.shown.at(-1)
  assert.equal(last.kept, true); assert.match(last.error, /key on this computer wasn't deleted/)
  assert.equal(JSON.stringify([...p.s.m]), stored); assert.equal(p.idb.deleted.length, 0)
  delete p.app.says.delete
  await p.retry()
  assert.equal(p.shown.at(-1).error, ""); assert.ok(!p.shown.at(-1).kept)
  assert.equal(loadSession(p.s), null); assert.ok(!p.app.files.has(A))
  assert.equal(p.app.ops().filter(o => o === "signout").length, 1, "not asked twice")
})

test("a second click while the app is asking asks nothing more", async () => {
  let yes
  const p = page({ says: { signout: (q, app) => new Promise(r => { yes = () => r(app.does.signout(q)) }) } })
  const one = p.signOut(), two = p.signOut()
  await two; await new Promise(r => setTimeout(r, 10))
  assert.equal(p.app.ops().filter(o => o === "signout").length, 1)
  yes(); await one
  assert.equal(p.restarted, 1)
})
