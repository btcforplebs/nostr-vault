// W2 + W4 (bug review 12-09): a new private group never reaches the 10009's public tags before its 39000 lands, and a
// private part this session can't open doesn't drop the private groups (or a pending leave of one) from the rows.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { groupRef } from "../src/net/group-ref.js"
import { groupStore, writeGroupList } from "../src/net/groups-list.js"
import { groupHidden, keepUnopenedPrivate, listEntriesRead } from "../src/net/groups-list-private.js"

const sk = generateSecretKey(), me = getPublicKey(sk)
const key = nip44.getConversationKey(sk, me)
const crypto = { encrypt: async (_p, t) => nip44.encrypt(t, key), decrypt: async (_p, c) => nip44.decrypt(c, key) }
const R = "wss://groups.example.com"
const ref = id => groupRef(R, id).ref

test("W2: hidden with no 39000 yet: a create's closed intent, else a new join is private, a public row stays public", () => {
  const pub = [["group", "open", R, "Open"]]
  assert.equal(groupHidden(ref("new"), undefined, true, pub), true, "create asked closed")
  assert.equal(groupHidden(ref("new"), undefined, false, pub), false, "create asked open")
  assert.equal(groupHidden(ref("new"), undefined, undefined, pub), true, "unknown new join: encrypted part")
  assert.equal(groupHidden(ref("open"), undefined, undefined, pub), false, "already public: not moved")
  assert.equal(groupHidden(ref("open"), { isClosed: true }, undefined, pub), true, "the 39000 wins")
  assert.equal(groupHidden(ref("new"), { isClosed: false, isPrivate: false }, true, pub), false, "the 39000 wins over intent")
})

test("W2: a just-created closed group is written to the encrypted part, its name nowhere in the open", async () => {
  const store = groupStore({}, {}); store.joined({ ref: ref("secretnew"), name: "Secret Club" })
  const published = { id: "p", tags: [["group", "open", R, "Open"]], content: "" }
  const calls = []
  const ctx = { session: { pubkey: me, method: "nip07" }, signer: { signEvent: async () => ({}), crypto } }
  await writeGroupList({ ctx, me, published, checked: true, store, hidden: r => groupHidden(r, undefined, undefined, published.tags),
    publish: async (c, k, tags, o) => { calls.push({ tags, content: o.content }); return { event: { tags, content: o.content } } } })
  assert.deepEqual(calls[0].tags, published.tags, "public tags unchanged")
  assert.ok(!JSON.stringify(calls[0]).includes("Secret Club"))
  assert.deepEqual(JSON.parse(await crypto.decrypt(me, calls[0].content)), [["group", "secretnew", R, "Secret Club"]])
})

test("W2: createGroup hands its closed setting to the rows before the 9002", () => {
  const src = readFileSync(new URL("../src/net/groups-admin.js", import.meta.url), "utf8")
  assert.match(src, /K\.added\(ref, [^\n]*details\.closed/)
})

test("W4: a private part that won't open keeps the private groups held before; a public group dropped elsewhere goes", async () => {
  const ev = { tags: [["group", "open", R, "Open"]], content: "AgAAAAAAgarbage" }
  const read = await listEntriesRead(ev, { crypto, me })
  assert.equal(read.unopened, true)
  assert.deepEqual(read.entries.map(e => e.ref.id), ["open"])
  const before = [{ ref: ref("open"), name: "Open" }, { ref: ref("gone"), name: "Gone" }, { ref: ref("secret"), name: "S" }]
  const beforeTags = [["group", "open", R, "Open"], ["group", "gone", R, "Gone"]]
  const kept = keepUnopenedPrivate(read.entries, before, beforeTags, {})
  assert.deepEqual(kept.map(e => e.ref.id), ["open", "secret"])
  // With the store: a pending leave of the private group is not taken as done.
  const store = groupStore({}, {}); store.left(ref("secret"))
  store.setRemote(kept)
  assert.deepEqual(store.leaves.map(r => r.id), ["secret"])
})

test("W4: a private part that opens is read as is (nothing kept from before)", async () => {
  const content = await crypto.encrypt(me, JSON.stringify([["group", "secret", R, "S"]]))
  const read = await listEntriesRead({ tags: [], content }, { crypto, me })
  assert.equal(read.unopened, false)
  assert.deepEqual(read.entries.map(e => e.ref.id), ["secret"])
})
