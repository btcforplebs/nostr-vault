// W-O4 (outbox model): e, q and p tags carry a relay hint, the person's first public outbox. Throwaway keys, stubbed
// pool and lookups: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { publishKind, sameUnsent } from "../src/net/sync.js"
import { publishAction, reactionTemplate, replyTags, quoteOf, repostTemplate } from "../src/net/actions.js"
import { forgetInboxLists, outboxesOf, outboxHintsFor, setInboxLookup } from "../src/net/inbox-targets.js"
import { fillHints, hintPeople, unhinted, withRelayHints, HINT_WAIT_MS } from "../src/net/relay-hints.js"

const now = Math.floor(Date.now() / 1000)
const me = generateSecretKey(), alice = generateSecretKey(), bob = generateSecretKey()
const pk = sk => getPublicKey(sk)
const A = pk(alice), B = pk(bob)
const note = (sk, tags = [], kind = 1) => finalizeEvent({ kind, created_at: now - 60, tags, content: "hi" }, sk)
const hints = new Map([[A, "wss://alice-out.example.com"], [B, "wss://bob-out.example.com"]])

test("a reply's e tags get their author's outbox, p tags the person's, and a set hint is kept", () => {
  const root = note(alice), parent = note(bob, [["e", root.id, "", "root", A], ["p", A]])
  const tags = replyTags(parent)
  const out = fillHints(tags, 1, hints)
  assert.deepEqual(out, [
    ["e", root.id, "wss://alice-out.example.com", "root", A],
    ["e", parent.id, "wss://bob-out.example.com", "reply", B],
    ["p", B, "wss://bob-out.example.com"],
    ["p", A, "wss://alice-out.example.com"],
  ])
  const kept = fillHints([["e", root.id, "wss://seen.example.com", "root", A]], 1, hints)
  assert.deepEqual(kept, [["e", root.id, "wss://seen.example.com", "root", A]])
})

test("a like or repost hints its e tag with the one person it tags; a q tag with its author slot", () => {
  const n = note(alice)
  const like = reactionTemplate(n)
  assert.equal(fillHints(like.tags, 7, hints)[0][2], "wss://alice-out.example.com")
  assert.equal(fillHints(repostTemplate(n).tags, 6, hints)[0][2], "wss://alice-out.example.com")
  const q = quoteOf(n, "look")
  assert.deepEqual(fillHints(q.tags, 1, hints), [["q", n.id, "wss://alice-out.example.com", A], ["p", A, "wss://alice-out.example.com"]])
  // A kind-1 e tag with no author slot names nobody: no guess from the p tags.
  assert.deepEqual(fillHints([["e", n.id, ""], ["p", B]], 1, hints)[0], ["e", n.id, ""])
})

test("nobody's list found: tags unchanged; people asked once each", () => {
  const tags = replyTags(note(bob, [["p", A]]))
  assert.deepEqual(fillHints(tags, 1, new Map()), tags)
  assert.deepEqual(hintPeople(tags, 1).sort(), [A, B].sort())
})

test("an outbox hint is public wss only: never loopback, LAN, ws:// or a read-only relay", () => {
  const ev = finalizeEvent({ kind: 10002, created_at: now, content: "", tags: [
    ["r", "ws://127.0.0.1:4869"], ["r", "wss://192.168.1.2"], ["r", "wss://in.example.com", "read"], ["r", "wss://out.example.com/", "write"],
  ] }, alice)
  assert.deepEqual(outboxesOf(ev), ["wss://out.example.com"])
})

test("outboxHintsFor uses the same 10002 lookup and cache as the inboxes", async () => {
  forgetInboxLists()
  let asks = 0
  const query = async () => { asks++; return [finalizeEvent({ kind: 10002, created_at: now, content: "", tags: [["r", "wss://a-out.example.com", "write"], ["r", "wss://a-in.example.com", "read"]] }, alice)] }
  assert.equal((await outboxHintsFor([A], { query })).get(A), "wss://a-out.example.com")
  await outboxHintsFor([A], { query })
  assert.equal(asks, 1)
})

test("withRelayHints: only kinds that reach people, the lookup waits 1.5 s, a failure leaves the tags", async () => {
  const tags = [["p", A]]
  let wait
  const lookup = async (people, o) => { wait = o.wait; return hints }
  assert.deepEqual(await withRelayHints(tags, 1, { lookup }), [["p", A, "wss://alice-out.example.com"]])
  assert.equal(wait, HINT_WAIT_MS)
  assert.equal(await withRelayHints(tags, 3, { lookup }), tags, "a follow list is never touched")
  assert.equal(await withRelayHints(tags, 1, { lookup: async () => { throw new Error("down") } }), tags)
})

test("a retry after no relay took it still matches the built note, hints or not (no second note signed)", () => {
  const tags = replyTags(note(bob, [["p", A]]))
  const signed = { kind: 1, content: "re", tags: [...fillHints(tags, 1, hints), ["client", "Nostr Vault"]] }
  assert.ok(sameUnsent(signed, { content: "re", tags }))
  assert.ok(!sameUnsent(signed, { content: "re", tags: [["p", A]] }))
  assert.deepEqual(unhinted([["p", A, "wss://x.example.com"], ["e", "id", "wss://y", "root", B], ["t", "x", "y"]]), [["p", A], ["e", "id", "", "root", B], ["t", "x", "y"]])
})

test("the publish paths sign with the hints in", async t => {
  setInboxLookup(async () => new Map(), async () => hints)
  t.after(() => setInboxLookup(null))
  t.mock.method(pool, "publish", urls => urls.map(() => Promise.resolve("")))
  globalThis.location = { hostname: "vault.example.com", hash: "" }
  t.after(() => { delete globalThis.location })
  const signer = { signEvent: async tpl => finalizeEvent(tpl, me) }
  const vault = { outbox: { event: async () => ({ ok: true, message: "" }), query: async () => [] }, feed: { query: async () => [] } }
  const r = await publishKind(vault, signer, pk(me), 1, "re", ["wss://mine.example.com"], [["p", A]])
  assert.deepEqual(r.event.tags[0], ["p", A, "wss://alice-out.example.com"])
  const ctx = { session: { pubkey: pk(me) }, signer, vault, account: { relays: { read: ["wss://mine.example.com"], write: ["wss://mine.example.com"] } } }
  const { event } = await publishAction(ctx, reactionTemplate(note(alice)))
  assert.equal(event.tags[0][2], "wss://alice-out.example.com")
})
