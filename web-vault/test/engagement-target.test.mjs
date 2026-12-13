// A reaction, repost or zap is counted on the note it is for (net/engagement-target.js). Test ids only.
import test from "node:test"
import assert from "node:assert/strict"
import { engagementTarget } from "../src/net/engagement-target.js"

test("a reaction is for its last e tag, a repost or zap for its first", () => {
  const tags = [["e", "root", "", "root"], ["e", "reply"], ["p", "x"]]
  assert.equal(engagementTarget({ kind: 7, tags }), "reply")
  assert.equal(engagementTarget({ kind: 6, tags }), "root")
  assert.equal(engagementTarget({ kind: 9735, tags: [["p", "x"], ["e", "z"]] }), "z")
  assert.equal(engagementTarget({ kind: 7, tags: [["p", "x"]] }), null)
  assert.equal(engagementTarget({ kind: 1, tags }), null)
})
