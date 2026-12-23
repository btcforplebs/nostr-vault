// A signer that never answers doesn't hold up the list: its change fails after a minute, the next one goes out, and a
// signature that comes late is thrown away (Tron's review of PR 4131). A minute passes at once here; throwaway keys,
// and nothing leaves this process.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
const real = globalThis.setTimeout, minute = () => { globalThis.setTimeout = (f, ms, ...a) => real(f, ms === 60_000 ? 150 : ms, ...a) }
minute()
const { setFollow } = await import("../src/net/follows.js")
const { setBlock, resetBlocks } = await import("../src/net/blocks.js")
const { changeBookmark } = await import("../src/net/bookmarks.js")
const { entryFor } = await import("../src/net/bookmark-entries.js")
const { extensionSigner } = await import("../src/signer/nip07.js")

const wait = ms => new Promise(r => real(r, ms)), pk = () => getPublicKey(generateSecretKey()), now = () => Math.floor(Date.now() / 1000)
const RELAYS = ["wss://one.example", "wss://two.example"]
/** An account with one list of `kind`; `ext`: the pretend extension's calls. */
function account(kind, ext, content = "") {
  const sk = generateSecretKey(), me = getPublicKey(sk), stored = []
  const held = [finalizeEvent({ kind, created_at: now() - 60, tags: [["p", pk()]], content }, sk)]
  const find = f => held.filter(e => f.kinds.includes(e.kind)).sort((a, b) => b.created_at - a.created_at).slice(0, 1)
  const relayList = finalizeEvent({ kind: 10002, created_at: now() - 60, tags: RELAYS.map(r => ["r", r]), content: "" }, sk)
  globalThis.nostr = { getPublicKey: async () => me, ...ext(sk) }
  const ctx = { session: { pubkey: me, method: "nip07" }, signer: extensionSigner(me), account: { relays: { read: RELAYS, write: RELAYS, listed: RELAYS } },
    vault: { outbox: { query: async f => find(f), event: async e => { stored.push(e); return { ok: true, message: "" } } } } }
  return { sk, me, ctx, held, stored, newest: () => find({ kinds: [kind] })[0],
    ask: async (_url, f) => ({ events: f.kinds.includes(10002) ? [relayList] : find(f), answered: true }),
    publish: (urls, ev) => { held.push(ev); return urls.map(() => Promise.resolve("")) } }
}
/** A pretend encryption: what goes out must open again (private-list-part.js). */
const shut = text => Buffer.from(text).toString("base64"), opened = text => Buffer.from(text, "base64").toString()
const said = p => p.then(() => "ok", e => String(e.message))

test("a follow: the next goes out, and the late signature is neither sent nor kept", async () => {
  let answer, asked = 0
  const acc = account(3, sk => ({ signEvent: t => asked++ ? Promise.resolve(finalizeEvent(t, sk)) : new Promise(r => { answer = () => r(finalizeEvent(t, sk)) }) }))
  const b = pk(), c = pk()
  const follow = target => said(setFollow({ vault: acc.ctx.vault, signer: acc.ctx.signer, pubkey: acc.me, target, follow: true, readRelays: RELAYS, writeRelays: RELAYS, ownRelays: RELAYS, ask: acc.ask, publish: acc.publish }))
  const [first, second] = await Promise.all([follow(b), follow(c)])
  assert.match(first, /Nothing changed/); assert.equal(second, "ok"); assert.equal(asked, 2)
  answer(); await wait(50)
  assert.equal(acc.held.length, 2); assert.equal(acc.stored.length, 1)
  const people = acc.newest().tags.map(t => t[1])
  assert.ok(people.includes(c)); assert.ok(!people.includes(b))
})

test("a block: neither the signature nor the private part holds the next one", async () => {
  for (const stuck of ["signEvent", "encrypt", "decrypt"]) {
    resetBlocks()
    let calls = 0
    const once = (name, f) => (...a) => name === stuck && !calls++ ? new Promise(() => {}) : Promise.resolve(f(...a))
    const acc = account(10000, sk => ({ signEvent: once("signEvent", t => finalizeEvent(t, sk)), nip44: { encrypt: once("encrypt", (_p, t) => shut(t)), decrypt: once("decrypt", (_p, t) => opened(t)) } }), stuck === "signEvent" ? "" : shut("[]"))
    const b = pk(), c = pk(), opts = { isPrivate: stuck !== "signEvent", ask: acc.ask, publish: acc.publish }
    const [first, second] = await Promise.all([said(setBlock(acc.ctx, b, opts)), said(setBlock(acc.ctx, c, opts))])
    assert.match(first, /didn't answer within a minute/, stuck); assert.equal(second, "ok", stuck)
    const saved = JSON.stringify(acc.newest().tags) + opened(acc.newest().content)
    assert.ok(saved.includes(c), stuck); assert.ok(!saved.includes(b), stuck)
  }
})

test("a bookmark: the next goes out", async () => {
  let asked = 0
  const acc = account(10003, sk => ({ signEvent: t => asked++ ? Promise.resolve(finalizeEvent(t, sk)) : new Promise(() => {}) }))
  const opts = { latest: async () => ({ event: acc.newest(), checked: true }), publish: async (ctx, kind, tags, { previous }) => {
    const event = await ctx.signer.signEvent({ kind, tags, content: "", created_at: previous.created_at + 1 }); acc.held.push(event); return { event } } }
  const note = () => ({ kind: 1, id: pk(), tags: [] }), a = note(), b = note()
  const [first, second] = await Promise.all([said(changeBookmark(acc.ctx, entryFor(a), "add", opts)), said(changeBookmark(acc.ctx, entryFor(b), "add", opts))])
  assert.match(first, /nothing was changed/); assert.equal(second, "ok")
  assert.ok(acc.newest().tags.some(t => t[1] === b.id)); assert.ok(!acc.newest().tags.some(t => t[1] === a.id))
})

test("a bunker keeps its own limit and words", async () => {
  const { timedSigner } = await import("../src/net/in-turn.js")
  const bunker = { method: "nip46", signEvent: async () => { throw new Error("its own words") } }
  await assert.rejects(timedSigner(bunker).signEvent({}), /its own words/)
})
