// W-O3 (outbox model): a thread also reads its replies from the opened note's author's and the root author's inbox
// relays, since replies are sent there (NIP-65). Test keys and stubbed relays only: no real relay is reached.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, finalizeEvent, getPublicKey } from "nostr-tools/pure"
import { syncThread, threadAuthors } from "../src/net/thread.js"
import { pool } from "../src/net/pool.js"

const now = Math.floor(Date.now() / 1000)
const author = generateSecretKey(), mid = generateSecretKey(), replier = generateSecretKey()
const root = finalizeEvent({ kind: 1, created_at: now - 600, tags: [], content: "root" }, author)
const reply = (parent, sk, i) => finalizeEvent({ kind: 1, created_at: now - 500 + i, tags: [["e", root.id, "", "root", getPublicKey(author)], ["e", parent.id, "", "reply", parent.pubkey]], content: `reply ${i}` }, sk)
const matches = (f, e) => (!f.ids || f.ids.includes(e.id)) && (!f.kinds || f.kinds.includes(e.kind)) &&
  (!f["#e"] || e.tags.some(t => t[0] === "e" && f["#e"].includes(t[1])))
const feedOf = events => ({
  query: async f => events.filter(e => matches(f, e)),
  event: async ev => { if (!events.some(e => e.id === ev.id)) events.push(ev); return { ok: true } },
})

// Each relay holds its own events; every subscription is logged with the relay asked.
function stubRelays(t, held) {
  const asked = []
  const subscribeEose = pool.subscribeEose, querySync = pool.querySync
  pool.subscribeEose = ([url], f, p) => {
    asked.push({ url, f })
    queueMicrotask(() => { for (const e of held[url] ?? []) if (matches(f, e)) p.onevent(e); p.onclose?.(["closed automatically on eose"]) })
    return { close() {} }
  }
  pool.querySync = async () => { throw new Error("no list lookup on a real relay here") }
  t.after(() => { pool.subscribeEose = subscribeEose; pool.querySync = querySync })
  return asked
}

test("the thread's authors: the opened note's and the root's (from the root e tag), once each", () => {
  const r = reply(root, mid, 1)
  assert.deepEqual(threadAuthors(r), [getPublicKey(mid), getPublicKey(author)])
  assert.deepEqual(threadAuthors(root), [getPublicKey(author)])
  assert.deepEqual(threadAuthors(null), [])
})

test("replies only in the root author's inbox are found, and deeper rounds ask that inbox too", async t => {
  const r1 = reply(root, mid, 1)           // on the reader's relay
  const r2 = reply(root, replier, 2)       // only in the author's inbox
  const r3 = reply(r2, replier, 3)         // a reply to r2, tagging only r2 (old positional style), inbox only
  const r3old = finalizeEvent({ kind: 1, created_at: now - 400, tags: [["e", r2.id]], content: "deep" }, replier)
  const asked = stubRelays(t, {
    "wss://mine.example.com": [root, r1],
    "wss://author-in.example.com": [r2, r3, r3old],
  })
  const store = [root]
  const lookups = []
  const inboxes = async (pks, opts) => { lookups.push({ pks, relays: opts.relays }); return new Map([[getPublicKey(author), ["wss://author-in.example.com", "wss://MINE.example.com"]]]) }
  const synced = await syncThread({ feed: feedOf(store) }, root.id, ["wss://mine.example.com"], { settle: 5, maxWait: 300, inboxes })
  await synced.done
  assert.deepEqual(lookups, [{ pks: [getPublicKey(author)], relays: ["wss://mine.example.com"] }])
  for (const e of [r1, r2, r3, r3old]) assert.ok(store.some(x => x.id === e.id), e.content)
  const inboxAsks = asked.filter(a => a.url === "wss://author-in.example.com")
  assert.ok(inboxAsks.some(a => a.f["#e"]?.includes(root.id)), "the inbox is asked for the root's replies")
  assert.ok(inboxAsks.some(a => a.f["#e"]?.includes(r2.id)), "and for the deeper round")
  assert.ok(!asked.some(a => a.url.toLowerCase() === "wss://mine.example.com" && a.url !== "wss://mine.example.com"), "a relay already asked isn't added again")
})

test("no list found, or the lookup fails: the thread opens from the reader's relays as before", async t => {
  const r1 = reply(root, mid, 1)
  const asked = stubRelays(t, { "wss://mine.example.com": [root, r1] })
  for (const inboxes of [async () => new Map(), async () => { throw new Error("down") }]) {
    const store = [root]
    const synced = await syncThread({ feed: feedOf(store) }, root.id, ["wss://mine.example.com"], { settle: 5, maxWait: 300, inboxes })
    await synced.done
    assert.ok(store.some(x => x.id === r1.id))
  }
  assert.ok(asked.every(a => a.url === "wss://mine.example.com"))
})
