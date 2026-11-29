// Recover a List's merge against the Lazarus 0.7 review (RESEARCH/NV_LAZARUS_07_GAPS_2026_11_29.md, Logen 2026-11-29):
//  2  an unread private part at H or N keeps the entry out, on short and relay lists too
//  4A the current list's entries keep its form; only entries coming back go private
//  3A merge kinds: no 10050 (single-version restore), 10006 counted like follows and mutes; Vault extras kept
// The iPhone/Mac and Android merges mirror these. Throwaway keys; nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { openVersion, buildMerge, mergedTags, MERGE_KINDS } from "../src/net/list-version-merge.js"

const SK = generateSecretKey(), ME = getPublicKey(SK)
const KEY = nip44.v2.utils.getConversationKey(SK, ME)
const P = n => n.toString(16).padStart(64, "0")
const range = (a, b) => Array.from({ length: b - a + 1 }, (_, i) => a + i)
const ev = (kind, tags, created_at, content = "", from = ["vault"]) => ({ ...finalizeEvent({ kind, created_at, tags, content }, SK), from })
const enc = tags => nip44.v2.encrypt(JSON.stringify(tags), KEY)
const open = c => nip44.v2.decrypt(c, KEY)
const opened = evs => Promise.all(evs.map(e => openVersion(e, open)))
const someoneElses = () => nip44.v2.encrypt(JSON.stringify([["p", P(99)]]), nip44.v2.utils.getConversationKey(generateSecretKey(), ME))
const mutes = ns => ns.map(n => ["p", P(n)])
const rowOf = (rows, v) => rows.find(r => r.tag[1] === v)

test("2 short list, N unread: the entry stays out, unticked", async () => {
  const [h, n, cur] = await opened([ev(10000, mutes(range(1, 5)), 10), ev(10000, mutes(range(1, 4)), 20, someoneElses()), ev(10000, mutes(range(1, 4)), 30)])
  const r = rowOf(buildMerge({ current: cur, picked: [h], all: [cur, n, h] }), P(5))
  assert.deepEqual([r.status, r.ticked], ["unsure", false])
})

test("2 relay list, H or N unread: the entry stays out, unticked", async () => {
  const urls = range(1, 3).map(k => ["relay", `wss://r${k}.example`])
  // N unread.
  const [h, n, cur] = await opened([ev(10007, urls, 10), ev(10007, urls.slice(1), 20, someoneElses()), ev(10007, urls.slice(1), 30)])
  const r = rowOf(buildMerge({ current: cur, picked: [h], all: [cur, n, h] }), "wss://r1.example")
  assert.deepEqual([r.status, r.ticked], ["unsure", false])
  // H unread (its public part still holds the entry).
  const [h2, cur2] = await opened([ev(10007, urls, 10, someoneElses()), ev(10007, urls.slice(1), 20)])
  const r2 = rowOf(buildMerge({ current: cur2, picked: [h2], all: [cur2, h2] }), "wss://r1.example")
  assert.deepEqual([r2.status, r2.ticked], ["unsure", false])
  // Both read: still comes back ticked, as before.
  const [h3, cur3] = await opened([ev(10007, urls, 10), ev(10007, urls.slice(1), 20)])
  assert.deepEqual([rowOf(buildMerge({ current: cur3, picked: [h3], all: [cur3, h3] }), "wss://r1.example").status], ["back"])
})

test("4A public now, private in an old version: stays public; private now, public before: stays private", async () => {
  const [old, cur] = await opened([ev(10000, [["p", P(2)]], 10, enc([["p", P(1)]])), ev(10000, [["p", P(1)]], 20, enc([["p", P(2)]]))])
  const rows = buildMerge({ current: cur, picked: [old], all: [cur, old] })
  assert.equal(rowOf(rows, P(1)).private, false)
  assert.equal(rowOf(rows, P(2)).private, true)
  const { tags, privateTags } = mergedTags(rows, cur)
  assert.deepEqual([tags, privateTags], [[["p", P(1)]], [["p", P(2)]]])
})

test("4A a returning entry private in any version, picked or not, comes back private", async () => {
  const [v1, v2, cur] = await opened([ev(10000, mutes([1, 5]), 10), ev(10000, mutes([1]), 20, enc(mutes([5]))), ev(10000, [], 30)])
  const rows = buildMerge({ current: cur, picked: [v1], all: [cur, v2, v1] })
  assert.equal(rowOf(rows, P(5)).private, true)
})

test("3A merge kinds: no 10050; 3, 10000, 10003, 10006 and the Vault extras", () => {
  const kinds = MERGE_KINDS.map(k => k.kind)
  assert.ok(!kinds.includes(10050) && !kinds.includes(10002))
  for (const k of [3, 10000, 10003, 10006, 10063, 10007, 10015, 10001, 10004, 10030]) assert.ok(kinds.includes(k), `${k} merges`)
})

test("3A blocked relays count like mutes: a deliberate unblock in a list of 10 or more stays out", async () => {
  const urls = range(1, 12).map(k => ["relay", `wss://b${k}.example`])
  const [h, cur] = await opened([ev(10006, urls, 10), ev(10006, urls.slice(1), 20)])
  const r = rowOf(buildMerge({ current: cur, picked: [h], all: [cur, h] }), "wss://b1.example")
  assert.deepEqual([r.status, r.ticked], ["removed", false])
  // Under 10 still comes back (the under-10 rule is unchanged).
  const [s1, s2] = await opened([ev(10006, urls.slice(0, 4), 10), ev(10006, urls.slice(1, 4), 20)])
  assert.equal(rowOf(buildMerge({ current: s2, picked: [s1], all: [s2, s1] }), "wss://b1.example").status, "back")
})
