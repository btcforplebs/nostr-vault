// Two quick follows, blocks or bookmarks both stick, and one that fails doesn't hold up the next (web bug hunt
// 2026-12-22, #2). A relay that answers with what it held when it was asked, a slow one, and a throwaway key: nothing
// leaves this process.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { setFollow } from "../src/net/follows.js"
import { setBlock, loadBlocks, resetBlocks, pTags } from "../src/net/blocks.js"
import { setMutedWord } from "../src/net/muted-words.js"
import { changeBookmark } from "../src/net/bookmarks.js"
import { entryFor } from "../src/net/bookmark-entries.js"

const sk = generateSecretKey(), me = getPublicKey(sk)
const pk = () => getPublicKey(generateSecretKey())
const now = () => Math.floor(Date.now() / 1000)
const wait = ms => new Promise(r => setTimeout(r, ms))
const RELAYS = ["wss://one.example", "wss://two.example"]

/** An account whose one list, `first`, is on its relays and in its vault. `sign`: the signer, when not a plain one. */
function account(first, sign = async t => finalizeEvent(t, sk)) {
  const held = [first]
  const newest = f => held.filter(e => f.kinds.includes(e.kind)).sort((a, b) => b.created_at - a.created_at).slice(0, 1)
  return {
    held, newest: () => newest({ kinds: [first.kind] })[0],
    ask: async (_url, f) => { const events = newest(f); await wait(20); return { events, answered: true } },
    publish: (urls, ev) => { held.push(ev); return urls.map(() => Promise.resolve("")) },
    ctx: { session: { pubkey: me, method: "nip07" }, signer: { signEvent: sign }, account: { relays: { read: RELAYS, write: RELAYS, listed: RELAYS } },
      vault: { outbox: { query: async f => newest(f), event: async () => ({ ok: true, message: "" }) } } },
  }
}
const list = (kind, tags) => finalizeEvent({ kind, created_at: now() - 60, tags, content: "" }, sk)
// Follows and list items only: a saved follow list also carries this app's client tag (client-tag.js withOwnClientTag).
const values = ev => ev.tags.filter(t => t[0] !== "client").map(t => t[1])
/** A signer that says no the first time. */
const refusesOnce = () => { let n = 0; return async t => { if (!n++) throw new Error("not this one"); return finalizeEvent(t, sk) } }

const a = pk(), b = pk(), c = pk()
const follow = (acc, target, on = true) => setFollow({ vault: acc.ctx.vault, signer: acc.ctx.signer, pubkey: me, target, follow: on,
  readRelays: RELAYS, writeRelays: RELAYS, ownRelays: RELAYS, ask: acc.ask, publish: acc.publish })

test("two quick follows both stick; so does an unfollow made meanwhile", async () => {
  const acc = account(list(3, [["p", a]]))
  const [, second] = await Promise.all([follow(acc, b), follow(acc, c)])
  assert.deepEqual(values(acc.newest()), [a, b, c])
  assert.deepEqual(second.follows, [a, b, c])
  await Promise.all([follow(acc, a, false), follow(acc, pk())])
  assert.ok(!values(acc.newest()).includes(a))
})

test("a follow that fails says so, and the next one still goes out", async () => {
  const acc = account(list(3, [["p", a]]), refusesOnce())
  const [first, second] = await Promise.allSettled([follow(acc, b), follow(acc, c)])
  assert.equal(first.status, "rejected")
  assert.equal(second.status, "fulfilled")
  assert.deepEqual(values(acc.newest()), [a, c])
})

test("a quick block and muted word both stick (one list), and a refused one doesn't hold up the next", async t => {
  t.after(resetBlocks)
  for (const refused of [false, true]) {
    const acc = account(list(10000, [["p", a]]), refused ? refusesOnce() : undefined)
    resetBlocks()
    await loadBlocks(acc.ctx, [], { query: async () => [] })
    const opts = { ask: acc.ask, publish: acc.publish }
    const [first] = await Promise.allSettled([setBlock(acc.ctx, b, opts), setBlock(acc.ctx, c, opts), setMutedWord(acc.ctx, "spam", { isPrivate: false, ...opts })])
    assert.equal(first.status, refused ? "rejected" : "fulfilled")
    assert.deepEqual(pTags(acc.newest().tags), refused ? [a, c] : [a, b, c])
    assert.ok(acc.newest().tags.some(x => x[0] === "word" && x[1] === "spam"))
  }
})

test("two quick bookmarks both stick, and a refused one doesn't hold up the next", async () => {
  const note = id => ({ id: id.repeat(64), kind: 1, pubkey: a, tags: [] })
  for (const refused of [false, true]) {
    const acc = account(list(10003, [["e", "1".repeat(64)]]), refused ? refusesOnce() : undefined)
    const opts = {
      latest: async (_ctx, kind) => ({ event: (await acc.ask("", { kinds: [kind] })).events[0], checked: true }),
      publish: async (ctx, kind, tags, { previous }) => {
        const event = await ctx.signer.signEvent({ kind, tags, content: "", created_at: previous.created_at + 1 })
        acc.publish([], event)
        return { event }
      },
    }
    const [first] = await Promise.allSettled([changeBookmark(acc.ctx, entryFor(note("2")), "add", opts), changeBookmark(acc.ctx, entryFor(note("3")), "add", opts)])
    assert.equal(first.status, refused ? "rejected" : "fulfilled")
    assert.deepEqual(values(acc.newest()).map(x => x[0]), refused ? ["1", "3"] : ["1", "2", "3"])
  }
})
