// W1 (bug review 12-09): account A's list, still being read when the user switches to B, must never land as B's.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { getBlocks, loadBlocks, resetBlocks } from "../src/net/blocks.js"

const skA = generateSecretKey(), A = getPublicKey(skA)
const skB = generateSecretKey(), B = getPublicKey(skB)
const X = "c".repeat(64), Y = "d".repeat(64)
// A Haven route as far as blocks.js uses it: query by kind/author, event() keeping what it is given.
function emptyVault() {
  const evs = []
  return { outbox: {
    query: async f => evs.filter(e => f.kinds.includes(e.kind) && f.authors.includes(e.pubkey)),
    event: async ev => { evs.push(ev); return { ok: true, message: "" } },
  } }
}

test("a switch while A's list (with a private part) is still coming leaves B's list in force", async () => {
  resetBlocks()
  let release
  const gate = new Promise(r => { release = r })
  const listA = finalizeEvent({ kind: 10000, created_at: 500, tags: [["p", X]], content: "private-part" }, skA)
  const listB = finalizeEvent({ kind: 10000, created_at: 100, tags: [["p", Y]], content: "" }, skB)
  const openerA = { decrypt: async () => JSON.stringify([]) }
  const loadA = loadBlocks({ vault: emptyVault(), session: { method: "nip07", pubkey: A } }, ["wss://a"],
    { opener: openerA, query: async () => { await gate; return [listA] } })
  await new Promise(r => setTimeout(r, 20))
  await loadBlocks({ vault: emptyVault(), session: { method: "nip07", pubkey: B } }, ["wss://b"],
    { opener: { reason: "t" }, query: async () => [listB] })
  assert.equal(getBlocks().pubkey, B)
  release()
  await loadA
  await new Promise(r => setTimeout(r, 20))
  assert.equal(getBlocks().pubkey, B, "still B's")
  assert.deepEqual([...getBlocks().blocked], [Y], "B's own blocks, not A's")
})
