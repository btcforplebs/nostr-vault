// Group chat reveal (net/group-web-fold.js; Apple GroupWebFoldTests.swift, RESEARCH/NV_GROUP_WOT_REVEAL_2026_12_08.md).
import test from "node:test"
import assert from "node:assert/strict"
import { FOLDS, groupFold, splitGroupRows, foldContents, foldLabel } from "../src/net/group-web-fold.js"
import { muteSet } from "../src/net/blocks.js"

const ME = "e".repeat(64), F = "f".repeat(64), W = "a".repeat(64), S = "b".repeat(64)
const msg = (from, text = "hi", extra = {}) => ({ id: from.slice(0, 4) + text.length, from, text, at: 1, ...extra })

test("own, inside the trust set and revealed show; strangers fold", () => {
  const opts = { me: ME, follows: [F], trusted: new Set([F, W]), blocked: muteSet() }
  assert.equal(groupFold(msg(ME), opts), FOLDS.shown)
  assert.equal(groupFold({ id: "x", from: "", text: "sending", mine: true }, opts), FOLDS.shown)
  assert.equal(groupFold(msg(W), opts), FOLDS.shown)
  assert.equal(groupFold(msg(S), opts), FOLDS.outside)
  const m = msg(S)
  assert.equal(groupFold(m, { ...opts, revealed: new Set([m.id]) }), FOLDS.shown)
})

test("fails closed: no trust set yet = your follows only", () => {
  const opts = { me: ME, follows: [F], trusted: null }
  assert.equal(groupFold(msg(F), opts), FOLDS.shown)
  assert.equal(groupFold(msg(W), opts), FOLDS.outside)
})

test("blocked people and muted words fold as blocked, even inside your web", () => {
  const blocked = muteSet([F], [["word", "spoiler"]])
  const opts = { me: ME, follows: [F], trusted: new Set([F, W]), blocked }
  assert.equal(groupFold(msg(F), opts), FOLDS.blocked)
  assert.equal(groupFold(msg(W, "big Spoiler here"), opts), FOLDS.blocked)
  assert.equal(groupFold(msg(W, "spoilers are fine"), opts), FOLDS.shown) // whole words only
  assert.equal(groupFold(msg(ME, "spoiler"), opts), FOLDS.shown) // your own words never fold
})

test("splitGroupRows maps every row", () => {
  const rows = [msg(F), msg(S)]
  const folds = splitGroupRows(rows, { me: ME, follows: [F], trusted: new Set([F]) })
  assert.deepEqual([...folds.values()], [FOLDS.shown, FOLDS.outside])
})

test("labels match Apple word for word", () => {
  assert.equal(foldLabel(FOLDS.outside, foldContents("hello")), "Message from outside your web")
  assert.equal(foldLabel(FOLDS.outside, foldContents("https://x.io/a.jpg")), "Photo from outside your web")
  assert.equal(foldLabel(FOLDS.outside, foldContents("look https://x.io/a.jpg https://x.io/b.png https://x.io/c.mp4")),
    "2 photos, video and message from outside your web")
  assert.equal(foldLabel(FOLDS.blocked, foldContents("https://x.io/a.mp4 https://x.io/b.mov")), "2 videos from someone blocked or muted")
  assert.equal(foldLabel(FOLDS.outside, foldContents("")), "Message from outside your web")
})
