// A Vault reload asks each relay only for what came after its last full answer (V-W2, bug+perf board 12-05): the
// inbox, own likes/highlights and zaps given were asked whole on every reload, since `since` lived only in memory.
// Fake relays and stores: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { fetchInbound, fetchOwnExtras, fetchGivenZaps, fetchVault, relayMarks, readGiven, keepGiven, KEEP_GIVEN } from "../src/net/vault-lists.js"

const ME = "a".repeat(64), BOB = "b".repeat(64)
const now = () => Math.floor(Date.now() / 1000)
const memStorage = () => { const m = new Map(); return { m, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
let n = 0
const note = (kind = 1, at = now() - 100) => ({ id: (++n).toString(16).padStart(64, "0"), kind, pubkey: BOB, created_at: at, tags: [["p", ME]], content: "", sig: "" })
const store = (ok = true) => { const held = []; return { held, event: async ev => { held.push(ev); return { ok } }, query: async () => held } }
const answer = (evs, complete = true) => Object.assign([...evs], { complete })

test("a reload asks each relay only from its last full answer, not the newest page again", async () => {
  const storage = memStorage(), vault = { inbox: store(), outbox: store() }, asked = []
  const query = async ([url], f) => { asked.push([url, f]); return answer([note()]) }
  await fetchInbound(vault, ME, ["wss://a", "wss://b"], { storage, query })
  assert.ok(asked.every(([, f]) => f.since === undefined), "first visit: whole")
  const marks = relayMarks(ME, "inbound", storage)
  assert.ok(marks["wss://a"] > 0 && marks["wss://b"] > 0, "both relays answered in full and were kept: marked")
  asked.length = 0
  await fetchInbound(vault, ME, ["wss://a", "wss://b"], { storage, query })
  for (const [url, f] of asked) assert.equal(f.since, marks[url] - 60, `${url}: only since its mark, a minute's slack`)
})

test("a relay that didn't finish (timeout, refusal) keeps no mark", async () => {
  const storage = memStorage(), vault = { inbox: store(), outbox: store() }
  const query = async ([url]) => answer(url === "wss://slow" ? [] : [note()], url !== "wss://slow")
  await fetchInbound(vault, ME, ["wss://ok", "wss://slow"], { storage, query })
  assert.deepEqual(Object.keys(relayMarks(ME, "inbound", storage)), ["wss://ok"])
})

test("what Haven couldn't keep isn't marked: a reload would never ask for it again", async () => {
  const storage = memStorage(), vault = { inbox: store(false), outbox: store(false) }
  const query = async () => answer([note(7)])
  await fetchInbound(vault, ME, ["wss://a"], { storage, query })
  await fetchOwnExtras(vault, ME, ["wss://a"], { storage, query })
  assert.deepEqual(relayMarks(ME, "inbound", storage), {})
  assert.deepEqual(relayMarks(ME, "own", storage), {})
})

test("a zap receipt that couldn't be checked is drawn, not kept, and its relay isn't marked", async () => {
  const storage = memStorage(), vault = { inbox: store(), outbox: store() }
  await fetchInbound(vault, ME, ["wss://a"], { storage, query: async () => answer([note(9735)]), trust: async () => { throw new Error("lnurl down") } })
  assert.deepEqual(relayMarks(ME, "inbound", storage), {})
})

test("a full page from the mark leaves a gap below it: the mark stays put", async () => {
  const storage = memStorage(), vault = { inbox: store(), outbox: store() }
  await fetchInbound(vault, ME, ["wss://a"], { storage, query: async () => answer([note()]) })
  const first = relayMarks(ME, "inbound", storage)["wss://a"]
  storage.setItem(`nv-vault-relay-marks:inbound:${ME}`, JSON.stringify({ "wss://a": first - 1000 }))
  await fetchInbound(vault, ME, ["wss://a"], { storage, limit: 2, query: async () => answer([note(), note()]) })
  assert.equal(relayMarks(ME, "inbound", storage)["wss://a"], first - 1000)
  await fetchInbound(vault, ME, ["wss://a"], { storage, limit: 2, query: async () => answer([note()]) })
  assert.ok(relayMarks(ME, "inbound", storage)["wss://a"] >= first, "short of the page: all of it, the mark moves")
})

test("an ask from later than the mark (the notify watch's) doesn't move it", async () => {
  const storage = memStorage(), vault = { inbox: store(), outbox: store() }
  await fetchInbound(vault, ME, ["wss://a"], { since: now() - 30, storage, query: async () => answer([note()]) })
  assert.deepEqual(relayMarks(ME, "inbound", storage), {}, "never marked: stays unmarked")
})

test("nothing held here (a cleared store, a guest): the relays are asked whole and the marks start over", async () => {
  const storage = memStorage(), vault = { inbox: store(), outbox: store() }, asked = []
  storage.setItem(`nv-vault-relay-marks:inbound:${ME}`, JSON.stringify({ "wss://a": now() - 50 }))
  await fetchInbound(vault, ME, ["wss://a"], { held: false, storage, query: async (r, f) => { asked.push(f); return answer([note()]) } })
  assert.equal(asked[0].since, undefined)
})

test("fetchVault hands `held` to each marked ask; zaps given are kept between visits", async () => {
  const storage = memStorage()
  keepGiven(ME, [note(9735, now() - 10), note(9735, now() - 20)], storage)
  assert.equal(readGiven(ME, storage).length, 2)
  keepGiven(ME, Array.from({ length: KEEP_GIVEN + 5 }, (_, i) => note(9735, now() - i)), storage)
  assert.equal(readGiven(ME, storage).length, KEEP_GIVEN, "newest KEEP_GIVEN only")
  const got = {}
  const fetchers = Object.fromEntries(["fetchInbound", "fetchOwnExtras"].map(k => [k, async (v, me, r, o) => { got[k] = o.held; return [] }]))
  fetchers.fetchGivenZaps = async (me, r, o) => { got.fetchGivenZaps = o.held; return [] }
  fetchers.fetchFollowerLists = async () => []
  await fetchVault({}, ME, [], { fetchers, held: { inbound: true, own: false, given: true } })
  assert.deepEqual(got, { fetchInbound: true, fetchOwnExtras: false, fetchGivenZaps: true })
  const asked = []
  await fetchGivenZaps(ME, ["wss://a"], { storage, query: async (r, f) => { asked.push(f); return answer([]) } })
  await fetchGivenZaps(ME, ["wss://a"], { storage, query: async (r, f) => { asked.push(f); return answer([]) } })
  assert.equal(asked[0].since, undefined)
  assert.ok(asked[1].since > 0, "zaps given: only newer ones the second time")
})
