// Profile reach (src/net/profile-reach.js, Logen go 7be696c3): someone's kind 0 is read from the relays their 10002
// writes to, the two profile indexers and our relays, newest wins; a zap reads the lightning address fresh; a profile
// save also sends the user's 10002 to the indexers and says how many relays took it; ⋯ › Relays lists their 10002.
// Throwaway keys, fake relays: nothing leaves the machine.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { registerHooks } from "node:module"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    return { format: "module", source: code, shortCircuit: true }
  },
})

const { profileReadRelays, freshProfile, freshLightningAddress, shareRelayList, saveSummary, relayRows, theirRelayList, MAX_THEIR_RELAYS } = await import("../src/net/profile-reach.js")
const { saveProfile, formFields } = await import("../src/net/profile-edit.js")
const { getProfile } = await import("../src/net/profiles.js")
const { lightningOf } = await import("../src/net/zaps.js")
const { PROFILE_INDEXER_RELAYS } = await import("../src/net/pool.js")
const { toastSaveResult } = await import("../src/components/profile-save-toast.js")

const me = generateSecretKey(), mePk = getPublicKey(me)
const them = generateSecretKey(), themPk = getPublicKey(them)
const T0 = Math.floor(Date.now() / 1000) - 3600
const kind0 = (sk, content, at) => finalizeEvent({ kind: 0, created_at: at, tags: [], content: JSON.stringify(content) }, sk)
const list = (sk, tags, at = T0) => finalizeEvent({ kind: 10002, created_at: at, tags, content: "" }, sk)

function fakeVault(outbox = [], feed = []) {
  const route = evs => ({
    evs,
    async query(f) { return evs.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey))) },
    async event(ev) { evs.push(ev); return { ok: true } },
  })
  return { outbox: route([...outbox]), feed: route([...feed]) }
}
const ctxWith = (vault = fakeVault()) => ({
  vault, session: { pubkey: mePk }, account: { relays: { read: ["wss://mine.example"], write: ["wss://mine.example"] } },
  signer: { signEvent: async t => finalizeEvent(t, me) },
})
const noDirectory = { get: async () => new Map(), peek: () => undefined, file: () => {} }

test("profileReadRelays: their write relays first (public wss only, capped), both indexers, our relays; no damus", () => {
  const theirs = ["wss://few.example/", "ws://plain.example", "wss://192.168.1.5", "wss://box.local", ...Array.from({ length: 12 }, (_, i) => `wss://r${i}.example`)]
  const out = profileReadRelays(theirs, ["wss://mine.example"])
  assert.equal(out[0], "wss://few.example")
  for (const bad of ["ws://plain.example", "wss://192.168.1.5", "wss://box.local"]) assert.ok(!out.includes(bad), bad)
  assert.equal(out.filter(u => /^wss:\/\/r\d+\.example$/.test(u)).length, MAX_THEIR_RELAYS - 1)
  for (const u of [...PROFILE_INDEXER_RELAYS, "wss://mine.example"]) assert.ok(out.includes(u), u)
  assert.ok(!out.some(u => /damus|nos\.lol/.test(u)))
  assert.deepEqual(PROFILE_INDEXER_RELAYS, ["wss://purplepag.es", "wss://relay.primal.net"])
})

test("freshProfile: asks their write relays + indexers, newest signed copy wins over the one held, kept in /feed", async () => {
  const old = kind0(them, { name: "t", lud16: "old@pay.example" }, T0)
  const fresh = kind0(them, { name: "t", lud16: "new@pay.example" }, T0 + 60)
  const forged = { ...kind0(them, { lud16: "thief@pay.example" }, T0 + 120), sig: "00".repeat(64) }
  const future = kind0(them, { lud16: "later@pay.example" }, Math.floor(Date.now() / 1000) + 3600)
  const vault = fakeVault([], [old])
  let asked
  const query = async (relays, f) => { asked = relays; assert.deepEqual(f, { kinds: [0], authors: [themPk] }); return [old, fresh, forged, future] }
  const ev = await freshProfile(ctxWith(vault), themPk, { query, theirWrite: ["wss://their-only.example"] })
  assert.equal(ev.id, fresh.id)
  assert.equal(asked[0], "wss://their-only.example")
  for (const u of PROFILE_INDEXER_RELAYS) assert.ok(asked.includes(u))
  assert.equal(getProfile(themPk).lud16, "new@pay.example")
  assert.ok(vault.feed.evs.some(e => e.id === fresh.id))
})

test("freshProfile: their write relays come from the relay directory when not given", async () => {
  let asked
  const directory = { ...noDirectory, get: async pks => new Map([[pks[0], { status: "list", write: ["wss://dir.example"] }]]) }
  await freshProfile(ctxWith(), themPk, { directory, query: async r => { asked = r; return [] } })
  assert.equal(asked[0], "wss://dir.example")
})

test("freshLightningAddress: a zap pays the newest lud16 from the relays, not the copy held", async () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  const held = kind0(sk, { lud16: "old@pay.example" }, T0)
  const vault = fakeVault([], [held])
  const query = async () => [kind0(sk, { lud16: "new@pay.example" }, T0 + 10)]
  assert.deepEqual(await freshLightningAddress(ctxWith(vault), pk, lightningOf, { query, directory: noDirectory }), { lud16: "new@pay.example" })
  // No relay answers: the copy held still pays.
  const sk2 = generateSecretKey(), pk2 = getPublicKey(sk2)
  const v2 = fakeVault([], [kind0(sk2, { lud16: "kept@pay.example" }, T0)])
  assert.deepEqual(await freshLightningAddress(ctxWith(v2), pk2, lightningOf, { query: async () => { throw new Error("down") }, directory: noDirectory }), { lud16: "kept@pay.example" })
})

test("shareRelayList: the user's own 10002 goes, unchanged and unsigned again, to both indexers only", async () => {
  const mine = list(me, [["r", "wss://mine.example"]])
  let sent
  const out = await shareRelayList(ctxWith(), { lookup: async () => ({ outcome: "found", event: mine }), publish: (urls, ev) => { sent = { urls, ev }; return urls.map(() => Promise.resolve("")) } })
  assert.deepEqual(sent.urls, PROFILE_INDEXER_RELAYS)
  assert.equal(sent.ev, mine)
  assert.deepEqual(out.map(r => r.ok), [true, true])
  // No list, or someone else's: nothing is sent.
  let calls = 0
  const pub = urls => { calls++; return urls.map(() => Promise.resolve("")) }
  assert.deepEqual(await shareRelayList(ctxWith(), { lookup: async () => ({ outcome: "none" }), publish: pub }), [])
  assert.deepEqual(await shareRelayList(ctxWith(), { lookup: async () => ({ event: list(them, []) }), publish: pub }), [])
  assert.equal(calls, 0)
})

test("saveProfile: the kind 0 goes to the write relays and both indexers, then the 10002 to the indexers", async () => {
  const prev = kind0(me, { name: "me" }, T0)
  let profileUrls, shared
  const res = await saveProfile(ctxWith(), formFields(prev), { ...formFields(prev), lud16: "me@pay.example" }, {
    lookup: async () => ({ event: prev, asked: 1, answered: 1, netFound: true, fromNet: true }),
    publish: (urls, ev) => { if (ev.kind === 0) profileUrls = urls; return urls.map(() => Promise.resolve("")) },
    shareList: async (ctx, { publish }) => { shared = typeof publish; return [{ url: "wss://purplepag.es", ok: true }] },
  })
  for (const u of ["wss://mine.example", ...PROFILE_INDEXER_RELAYS]) assert.ok(profileUrls.includes(u), u)
  assert.deepEqual(await res.relayList, [{ url: "wss://purplepag.es", ok: true }])
  assert.equal(shared, "function")
  assert.deepEqual(saveSummary(await res.settled), { warn: false, message: "Saved to 3 relays, including purplepag.es and Primal" })
})

test("saveSummary: counts what took it, names the indexers that did, warns under two", () => {
  const r = (url, ok) => ({ url, ok })
  assert.deepEqual(saveSummary([r("wss://a.example", true), r("wss://purplepag.es", true), r("wss://relay.primal.net", false)]),
    { warn: false, message: "Saved to 2 relays, including purplepag.es" })
  assert.deepEqual(saveSummary([r("wss://relay.primal.net/", true), r("wss://purplepag.es", false)]),
    { warn: true, message: "Saved to only 1 relay, including Primal. People on other relays may still see your old profile." })
  assert.equal(saveSummary([r("wss://a.example", true), r("wss://b.example", true)]).message, "Saved to 2 relays")
  assert.equal(saveSummary([]).warn, true)
})

test("toastSaveResult: the toast says the summary once every relay answered; a warning is an error toast", async () => {
  let shown
  await toastSaveResult(Promise.resolve([{ url: "wss://purplepag.es", ok: true }]), { show: t => { shown = t } })
  assert.equal(shown.tone, "error")
  assert.match(shown.message, /^Saved to only 1 relay, including purplepag\.es\./)
  await toastSaveResult(Promise.resolve([{ url: "wss://purplepag.es", ok: true }, { url: "wss://relay.primal.net", ok: true }]), { show: t => { shown = t } })
  assert.deepEqual([shown.tone, shown.message], ["accent", "Saved to 2 relays, including purplepag.es and Primal"])
})

test("relayRows / theirRelayList: their 10002's relays, posting ones first, newest signed list, filed in the directory", async () => {
  const older = list(them, [["r", "wss://gone.example"]], T0)
  const newer = list(them, [["r", "wss://inbox.example", "read"], ["r", "wss://both.example/"], ["r", "wss://out.example", "write"], ["p", "x"]], T0 + 5)
  let filed
  const directory = { ...noDirectory, file: evs => { filed = evs } }
  const { event, rows } = await theirRelayList(ctxWith(), themPk, { directory, query: async () => [older, newer, { ...list(them, [["r", "wss://evil.example"]], T0 + 9), sig: "00".repeat(64) }] })
  assert.equal(event.id, newer.id)
  assert.deepEqual(rows, [
    { url: "wss://both.example", read: true, write: true },
    { url: "wss://out.example", read: false, write: true },
    { url: "wss://inbox.example", read: true, write: false },
  ])
  assert.deepEqual(filed, [newer])
  assert.deepEqual(relayRows(undefined), [])
  const none = await theirRelayList(ctxWith(), themPk, { directory, query: async () => [] })
  assert.equal(none.event, undefined)
})
