// The Vault search's "your own stuff" besides your notes (src/net/vault-mine.js): the notes you reposted, liked and
// bookmarked, resolved from the stores. Throwaway keys and fake stores.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { loadMine, targetOf, embedded } from "../src/net/vault-mine.js"

const key = () => { const sk = generateSecretKey(); return { sk, pk: getPublicKey(sk) } }
const A = key(), B = key()
let t = 1000
const ev = (who, kind, content, tags = []) => finalizeEvent({ kind, content, tags, created_at: t++ }, who.sk)
const store = evs => ({ asked: [], async query(f) {
  this.asked.push(f)
  return evs.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey)) && (!f.ids || f.ids.includes(e.id)))
} })

test("a repost's or like's note is its last e tag; an embedded repost is used only when it is that note", () => {
  const n = ev(B, 1, "hello")
  const rp = ev(A, 6, JSON.stringify(n), [["e", n.id], ["p", B.pk]])
  assert.equal(targetOf(rp), n.id)
  assert.equal(embedded(rp).id, n.id)
  const lying = ev(A, 6, JSON.stringify(n), [["e", "f".repeat(64)]])
  assert.equal(embedded(lying), null, "content that isn't the tagged note is not trusted")
  assert.equal(embedded(ev(A, 6, "", [["e", n.id]])), null)
})

test("loadMine: your reposts, likes (not downvotes) and bookmarks as their notes, newest first, each once", async () => {
  const n1 = ev(B, 1, "first"), n2 = ev(B, 1, "second"), n3 = ev(B, 1, "downvoted"), gone = "e".repeat(64)
  const feed = store([n1, n2, n3])
  const outbox = store([
    ev(A, 6, JSON.stringify(n1), [["e", n1.id]]), // embedded
    ev(A, 6, "", [["e", n2.id]]),                // looked up
    ev(A, 7, "+", [["e", n1.id]]), ev(A, 7, "🔥", [["e", n2.id]]), ev(A, 7, "-", [["e", n3.id]]), ev(A, 7, "+", [["e", gone]]),
    ev(B, 7, "+", [["e", n3.id]]),               // someone else's like
  ])
  const r = await loadMine([outbox, feed], A.pk, { bookmarked: async () => [n3, null, n3] })
  assert.deepEqual(r.reposts.map(e => e.id), [n2.id, n1.id])
  assert.deepEqual(r.likes.map(e => e.id), [n2.id, n1.id], "the downvote, the missing note and B's like are not yours")
  assert.deepEqual(r.bookmarks.map(e => e.id), [n3.id])
  assert.ok(outbox.asked.some(f => f.authors?.[0] === A.pk && f.kinds.includes(7)))
  assert.ok(!feed.asked.some(f => f.ids?.includes(n1.id) && !f.ids?.includes(n2.id)), "an embedded repost isn't looked up again")
})

test("loadMine: a bookmarks failure leaves the rest", async () => {
  const r = await loadMine([store([])], A.pk, { bookmarked: async () => { throw new Error("offline") } })
  assert.deepEqual(r, { reposts: [], likes: [], bookmarks: [] })
})
