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

test("until the block list loads, only your own and revealed messages show (Tron #3263 item 2)", () => {
  const opts = { me: ME, follows: [F], trusted: new Set([F]), blocked: muteSet(), blocksLoaded: false }
  assert.equal(groupFold(msg(F), opts), FOLDS.outside)
  assert.equal(groupFold(msg(ME), opts), FOLDS.shown)
  const m = msg(F)
  assert.equal(groupFold(m, { ...opts, revealed: new Set([m.id]) }), FOLDS.shown)
})

test("muted hashtags and threads fold from the row's tags (item 3)", () => {
  const blocked = muteSet([], [["t", "nsfw"], ["e", "c".repeat(64)]])
  const opts = { me: ME, follows: [F], trusted: new Set([F]), blocked }
  assert.equal(groupFold(msg(F, "look #nsfw", { tags: [["t", "nsfw"]] }), opts), FOLDS.blocked)
  assert.equal(groupFold(msg(F, "a reply", { tags: [["e", "c".repeat(64)]] }), opts), FOLDS.blocked)
  assert.equal(groupFold(msg(F, "plain", { tags: [] }), opts), FOLDS.shown)
})

test("Reveal opens blocked and muted rows too (Apple order; the chat clears revealed when blocks change)", () => {
  const m = msg(S), w = msg(W, "a spoiler")
  const opts = { me: ME, trusted: new Set([W]), blocked: muteSet([S], [["word", "spoiler"]]) }
  assert.equal(groupFold(m, opts), FOLDS.blocked)
  assert.equal(groupFold(w, opts), FOLDS.blocked)
  assert.equal(groupFold(m, { ...opts, revealed: new Set([m.id]) }), FOLDS.shown)
  assert.equal(groupFold(w, { ...opts, revealed: new Set([w.id]) }), FOLDS.shown)
})

test("imeta names Blossom photos and videos with no extension (item 5)", () => {
  const u = "https://blossom.example/" + "d".repeat(64), v = "https://blossom.example/" + "9".repeat(64)
  const tags = [["imeta", `url ${u}`, "m image/jpeg"], ["imeta", `url ${v}`, "m video/mp4"]]
  assert.equal(foldLabel(FOLDS.outside, foldContents(u, tags.slice(0, 1))), "Photo from outside your web")
  assert.equal(foldLabel(FOLDS.outside, foldContents(`${u} ${v}`, tags)), "Photo and video from outside your web")
  assert.equal(foldLabel(FOLDS.outside, foldContents("hi", tags.slice(1))), "Video and message from outside your web")
  assert.equal(foldLabel(FOLDS.outside, foldContents(u)), "Message from outside your web") // no imeta: the link is text
})
