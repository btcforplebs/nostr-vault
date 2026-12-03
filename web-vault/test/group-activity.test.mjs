// "Active recently" in a group (net/group-activity.js; Apple GroupActivityTests.swift): derived from loaded posts.
import test from "node:test"
import assert from "node:assert/strict"
import { ACTIVE_WINDOW, activeRecently } from "../src/net/group-activity.js"

const now = 1_800_000_000
const A = "a".repeat(64), B = "b".repeat(64), C = "c".repeat(64), ME = "e".repeat(64)

test("posted in the last 10 minutes, newest first, each once, never me", () => {
  const posts = [
    { from: A, at: now - 30 }, { from: B, at: now - 5 }, { from: A, at: now - 400 },
    { from: C, at: now - ACTIVE_WINDOW - 1 }, { from: ME, at: now - 1 },
  ]
  assert.deepEqual(activeRecently(posts, { me: ME, now }), [B, A])
})

test("the edge: exactly 10 minutes ago still counts; a second more doesn't", () => {
  assert.deepEqual(activeRecently([{ from: A, at: now - ACTIVE_WINDOW }], { now }), [A])
  assert.deepEqual(activeRecently([{ from: A, at: now - ACTIVE_WINDOW - 1 }], { now }), [])
})

test("blocked people and rows without an author (yours, still sending) are left out; case-folded", () => {
  const posts = [{ from: A.toUpperCase(), at: now }, { from: B, at: now }, { from: "", at: now }, { at: now }, null, { from: C, at: NaN }]
  assert.deepEqual(activeRecently(posts, { now, blocked: new Set([B]), me: ME.toUpperCase() }), [A])
  assert.deepEqual(activeRecently(undefined, { now }), [])
})
