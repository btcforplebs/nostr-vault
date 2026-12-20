import { test } from "node:test"
import assert from "node:assert/strict"
import { planBatches, markScanned, addNewNotes, scannedFromJson, OVERLAP } from "../scanned.mjs"

const pk = c => c.repeat(64)
const DAY = 86400
const SINCE = 100 * DAY

test("planBatches reads new keys from SINCE and known keys from their last scan less the overlap, by day", () => {
  const scanned = new Map([[pk("a"), 200 * DAY + 3 * 3600], [pk("b"), 200 * DAY + 20 * 3600], [pk("c"), 50 * DAY]])
  const plan = planBatches([pk("a"), pk("b"), pk("c"), pk("d")], scanned, SINCE)
  assert.deepEqual(plan, [
    { since: SINCE, authors: [pk("c"), pk("d")] },
    { since: 199 * DAY, authors: [pk("a")] },
    { since: 200 * DAY, authors: [pk("b")] },
  ])
  assert.ok(3 * 3600 < OVERLAP)
})

test("planBatches splits each since into batches", () => {
  const keys = Array.from({ length: 5 }, (_, i) => i.toString(16).repeat(64))
  assert.deepEqual(planBatches(keys, new Map(), SINCE, 2).map(b => b.authors.length), [2, 2, 1])
})

test("markScanned marks keys only when every healthy relay answered their filter", () => {
  const healthy = ["r1", "r2"]
  const next = markScanned(new Map([[pk("z"), 5]]), [
    { authors: [pk("a")], answered: ["r1", "r2", "r3"] },
    { authors: [pk("b")], answered: ["r1"] },
  ], healthy, 99)
  assert.equal(next.get(pk("a")), 99)
  assert.equal(next.has(pk("b")), false)
  assert.equal(next.get(pk("z")), 5)
})

test("addNewNotes adds only notes newer than a poster's last, once each", () => {
  const note = (id, who, at, client = "Nostr Vault on Web") => ({ id, pubkey: who, kind: 1, created_at: at, tags: [["client", client]], content: "" })
  const previous = new Map([[pk("a"), { first: 10, last: 50, notes: { Web: 3 } }]])
  const events = [note("1", pk("a"), 40), note("2", pk("a"), 60, "Nostr Vault on iOS"), note("2", pk("a"), 60, "Nostr Vault on iOS"), note("3", pk("b"), 70), note("4", pk("c"), 80)]
  const out = addNewNotes(previous, events, new Set([pk("a"), pk("b")]))
  assert.deepEqual(out.get(pk("a")), { first: 10, last: 60, notes: { Web: 3, iPhone: 1 } })
  assert.deepEqual(out.get(pk("b")), { first: 70, last: 70, notes: { Web: 1 } })
  assert.equal(out.has(pk("c")), false)
  assert.equal(previous.get(pk("a")).notes.iPhone, undefined)
})

test("scannedFromJson keeps only hex keys with times", () => {
  assert.deepEqual([...scannedFromJson({ [pk("a")]: 5, nope: 6, [pk("b")]: "x" })], [[pk("a"), 5]])
})
