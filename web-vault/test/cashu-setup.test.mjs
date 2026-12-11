// The built-in wallet's set-up on the web (W3), with A3's rules: nothing pre-picked, the follows count (NIP-87),
// Suggested, the paste check, Create off until a mint is ticked, and never a second wallet. Fakes only, no mint.
import test from "node:test"
import assert from "node:assert/strict"
import { canCreate, mintRows, normalizeMint, recommendCounts, SUGGESTED, trustLine } from "../src/net/cashu/mints.js"
import { checkMint, hasSatKeyset, parseMintName } from "../src/net/cashu/mint-probe.js"
import { createWallet, pairedLine, publishWallet, SETUP_LINES } from "../src/net/cashu/setup.js"

const me = "a".repeat(64), f1 = "b".repeat(64), f2 = "c".repeat(64), stranger = "d".repeat(64)
const rec = (pubkey, urls, k = "38172") => ({ pubkey, tags: [["k", k], ...urls.map(u => ["u", u])] })

test("mint URLs normalize like the engine's", () => {
  assert.equal(normalizeMint("mint.Example.com/"), "https://mint.example.com")
  assert.equal(normalizeMint("https://MINT.minibits.cash/Bitcoin/"), "https://mint.minibits.cash/Bitcoin")
  assert.equal(normalizeMint("http://127.0.0.1:3338"), "http://127.0.0.1:3338")
  assert.equal(normalizeMint("http://mint.example.com"), null)
  assert.equal(normalizeMint("https://mint.example.com?x=1"), null)
  assert.equal(normalizeMint("https://u:p@mint.example.com"), null)
  assert.equal(normalizeMint(""), null)
})

test("only people you follow count, once each, only for Cashu mints", () => {
  const counts = recommendCounts([
    rec(f1, ["https://mint.a.com", "https://mint.a.com/"]), rec(f1, ["https://mint.a.com"]),
    rec(f2, ["https://mint.a.com", "https://mint.b.com"]), rec(stranger, ["https://mint.b.com"]),
    rec(f2, ["https://mint.c.com"], "38173"),
  ], [f1, f2])
  assert.deepEqual(counts, { "https://mint.a.com": 2, "https://mint.b.com": 1 })
  assert.equal(trustLine(0), null)
  assert.equal(trustLine(1), "1 person you follow recommends it")
  assert.equal(trustLine(2), "2 people you follow recommend it")
})

test("the list: recommended first by count, then the Suggested ones; a suggested mint keeps its badge", () => {
  const rows = mintRows({ "https://mint.b.com": 1, "https://mint.a.com": 3, [SUGGESTED[1]]: 2 })
  assert.deepEqual(rows.map(r => r.url), ["https://mint.a.com", SUGGESTED[1], "https://mint.b.com", SUGGESTED[0], SUGGESTED[2]])
  assert.equal(rows[1].suggested, true)
  assert.equal(rows[0].suggested, false)
  assert.deepEqual(mintRows().map(r => r.url), SUGGESTED)
  assert.equal(mintRows()[0].name, "Minibits mint")
})

test("Create needs at least one mint: nothing is picked for you", () => {
  assert.equal(canCreate(new Set()), false)
  assert.equal(canCreate(new Set(["https://mint.a.com"])), true)
})

test("the paste check reads the mint's info and keysets", async () => {
  assert.equal(parseMintName({ nuts: {}, name: " Test " }, "https://x.com"), "Test")
  assert.equal(parseMintName({ nuts: {} }, "https://x.com/p"), "x.com/p")
  assert.equal(parseMintName({ name: "no nuts" }, "https://x.com"), null)
  assert.equal(hasSatKeyset({ keysets: [{ active: true, unit: "usd" }, { active: false, unit: "sat" }] }), false)
  assert.equal(hasSatKeyset({ keysets: [{ active: true, unit: "sat" }] }), true)
  assert.equal(hasSatKeyset({}), null)
  const mint = { "https://m.com/v1/info": { nuts: {}, name: "M" }, "https://m.com/v1/keysets": { keysets: [{ active: true, unit: "sat" }] } }
  assert.deepEqual(await checkMint("m.com/", async u => mint[u]), { ok: true, info: { url: "https://m.com", name: "M", takesSats: true } })
  assert.deepEqual(await checkMint("ftp://m.com", async () => ({})), { ok: false, why: "notAMintURL" })
  assert.deepEqual(await checkMint("m.com", async () => undefined), { ok: false, why: "unreachable" })
  assert.deepEqual(await checkMint("m.com", async () => ({ hello: 1 })), { ok: false, why: "notAMint" })
})

// A fake engine: mints, a key, and a rollover plan of one sealed 17375.
function fakeEngine({ bad = [] } = {}) {
  const calls = [], st = { mints: [], key: false, committed: [] }
  return {
    st, calls,
    async call(method, args) {
      calls.push(method)
      switch (method) {
        case "wallet_pubkey": return { has_key: st.key }
        case "mints": return [...st.mints]
        case "add_mint": st.mints.push(args.mint); if (bad.includes(args.mint)) throw Object.assign(new Error("no keysets"), { code: "error" }); return { url: args.mint }
        case "remove_mint": st.mints = st.mints.filter(m => m !== args.mint); return null
        case "create_wallet_key": st.key = true; return null
        case "rollover": return { events: st.key && !st.committed.length ? [{ kind: 17375, created_at: 1, tags: [], content: "[[\"privkey\",\"x\"]]", encrypt: true, where: "private" }] : [] }
        case "commit_published": st.committed.push(args.event_id); return null
      }
      throw new Error(method)
    },
  }
}
const fakeVault = (holds = [false]) => {
  const saved = []
  let i = 0
  return { saved, async query() { const h = holds[Math.min(i++, holds.length - 1)]; if (h === null) throw new Error("down"); return h ? [{ pubkey: me, kind: 17375 }] : [] },
    async event(ev) { saved.push(ev); return { ok: true } } }
}
const signer = { crypto: { encrypt: async (_p, t) => "sealed:" + Buffer.from(t).toString("base64") },
  signEvent: async t => ({ ...t, id: "e".repeat(64), pubkey: me, sig: "f" }) }

test("set-up: mints, then the key, then the Vault copy, sealed and committed", async () => {
  const engine = fakeEngine(), vault = fakeVault()
  const r = await createWallet({ me, mints: ["https://m.com"], engine, vault, signer })
  assert.deepEqual(r, { stage: "created", mints: ["https://m.com"] })
  assert.ok(engine.calls.indexOf("add_mint") < engine.calls.indexOf("create_wallet_key"))
  assert.equal(vault.saved.length, 1)
  assert.match(vault.saved[0].content, /^sealed:/)
  assert.deepEqual(engine.st.committed, ["e".repeat(64)])
})

test("set-up stops, making nothing, when it can't be sure there is no wallet", async () => {
  const cases = [
    [{ mints: [] }, SETUP_LINES.pick],
    [{ signer: { readOnly: true, crypto: {} } }, SETUP_LINES.readOnly],
    [{ vault: fakeVault([null]) }, SETUP_LINES.cantReachVault],
  ]
  for (const [over, line] of cases) {
    const engine = fakeEngine()
    const r = await createWallet({ me, mints: ["https://m.com"], engine, vault: fakeVault(), signer, ...over })
    assert.deepEqual(r, { stage: "stopped", line })
    assert.equal(engine.st.key, false)
    assert.deepEqual(engine.st.mints, [])
  }
  const paired = [{ name: "Logen's Mac", role: "mac" }]
  assert.match(pairedLine(paired), /paired with Logen's Mac/)
  assert.equal(pairedLine([{ name: "Firefox", role: "browser" }]), null)
  const r = await createWallet({ me, mints: ["https://m.com"], engine: fakeEngine(), vault: fakeVault(), signer, paired })
  assert.equal(r.stage, "stopped")
})

test("a wallet already on the Vault is opened, never a second made, in a paired browser too (W2)", async () => {
  for (const paired of [[], [{ name: "Logen's Mac", role: "mac" }]]) {
    const engine = fakeEngine()
    const r = await createWallet({ me, mints: ["https://m.com"], engine, vault: fakeVault([true]), signer, paired })
    assert.deepEqual(r, { stage: "found" })
    assert.equal(engine.st.key, false)
    assert.deepEqual(engine.st.mints, [])
  }
})

test("a wallet that lands on the Vault while mints are added: the mints go back out, no key", async () => {
  const engine = fakeEngine()
  const r = await createWallet({ me, mints: ["https://m.com"], engine, vault: fakeVault([false, true]), signer })
  assert.deepEqual(r, { stage: "found" })
  assert.equal(engine.st.key, false)
  assert.deepEqual(engine.st.mints, [])
})

test("a mint whose keysets fail is taken back out; none answering makes no wallet", async () => {
  const engine = fakeEngine({ bad: ["https://bad.com"] })
  const r = await createWallet({ me, mints: ["https://bad.com", "https://m.com"], engine, vault: fakeVault(), signer })
  assert.deepEqual(r.mints, ["https://m.com"])
  assert.deepEqual(engine.st.mints, ["https://m.com"])
  const none = fakeEngine({ bad: ["https://bad.com"] })
  const r2 = await createWallet({ me, mints: ["https://bad.com"], engine: none, vault: fakeVault(), signer })
  assert.equal(r2.stage, "stopped")
  assert.ok(r2.line.startsWith(SETUP_LINES.noMint))
  assert.equal(none.st.key, false)
})

test("the Vault copy is never sent unsealed or signed by another account", async () => {
  const engine = fakeEngine(); await engine.call("create_wallet_key")
  const plain = { ...signer, crypto: { encrypt: async (_p, t) => t } }
  assert.equal((await publishWallet({ engine, vault: fakeVault(), signer: plain, me })).failure, "encrypt")
  const other = { ...signer, signEvent: async t => ({ ...t, id: "1", pubkey: f1 }) }
  const vault = fakeVault()
  assert.equal((await publishWallet({ engine, vault, signer: other, me })).failure, "sign")
  assert.equal(vault.saved.length, 0)
})
