import { test } from "node:test"
import assert from "node:assert/strict"
import { liveGroups, livePillText } from "../src/net/group-live.js"
import { groupKey } from "../src/net/group-ref.js"

const ME = "a".repeat(64), P1 = "b".repeat(64), P2 = "c".repeat(64)
const ref = id => ({ relay: "wss://gang.nostrvault.app", id })
const state = (groups, me = ME) => ({
  me, entries: Object.keys(groups).map(id => ({ ref: ref(id) })),
  groups: new Map(Object.entries(groups).map(([id, voiceHere]) => [groupKey(ref(id)), { voiceHere }])),
})

test("a joined group with people in its 39004 is live, with how many", () => {
  const live = liveGroups(state({ room: [P1, P2], quiet: [], unknown: null }))
  assert.deepEqual([...live], [[groupKey(ref("room")), 2]])
})

test("an empty 39004 clears it; no 39004 yet is not live", () => {
  assert.equal(liveGroups(state({ room: [] })).size, 0)
  assert.equal(liveGroups(state({ room: null })).size, 0)
})

test("groups loaded for another account count as none", () => {
  assert.equal(liveGroups(state({ room: [P1] }, P2), ME).size, 0)
  assert.equal(liveGroups(state({ room: [P1] }), "").size, 0)
  assert.equal(liveGroups(state({ room: [P1] })).size, 1)
})

test("a group not joined (a preview) never counts", () => {
  const g = state({ room: [P1] }); g.entries = []
  assert.equal(liveGroups(g).size, 0)
})

test("pill text", () => assert.equal(livePillText(3), "Live · 3"))
