// A chat draws a page at a time (components/chat-pages.js): which messages are drawn, and what counts as new below them.
import test from "node:test"
import assert from "node:assert/strict"
import { CHAT_PAGE, hasNewer, mark, pageAround, pageOf, seenUpTo } from "../src/net/chat-page.js"
import { openChatAt, takeChatOpenAt } from "../src/net/chat-open-at.js"

const row = (i, more = {}) => ({ id: `m${String(i).padStart(4, "0")}`, at: 1000 + i, from: "bob", ...more })
const rows = Array.from({ length: 2000 }, (_, i) => row(i))
const other = () => false

test("opens at the newest page, and stays the newest page as messages come in", () => {
  assert.deepEqual(pageOf(rows), { start: 2000 - CHAT_PAGE, stop: 2000 })
  assert.deepEqual(pageOf([...rows, row(2000)]), { start: 2001 - CHAT_PAGE, stop: 2001 })
  assert.deepEqual(pageOf(rows.slice(0, 3)), { start: 0, stop: 3 })
  assert.deepEqual(pageOf([]), { start: 0, stop: 0 })
})

test("scrolled up, the first message drawn stays the first: older ones loaded above it and new ones below don't move it", () => {
  const from = mark(rows[1000])
  assert.deepEqual(pageOf(rows, { from }), { start: 1000, stop: 2000 })
  const grown = [row(-2), row(-1), ...rows, row(2000)]
  assert.equal(grown[pageOf(grown, { from }).start].id, rows[1000].id)
  // The message itself went (deleted, its sender blocked): the one after it takes its place.
  const less = rows.filter(r => r.id !== from.id)
  assert.equal(less[pageOf(less, { from }).start].id, rows[1001].id)
})

test("around one message: half a page before and after, up to the newest at the end; a failed send with an older time stays last", () => {
  const p = pageAround(rows, 700), { start, stop } = pageOf(rows, p)
  assert.deepEqual([start, stop], [675, 726])
  assert.equal(pageAround(rows, 1990).to, null)
  assert.equal(pageOf([...rows, row(700, { id: "failed", mine: true })], p).stop, 726)
})

test("messages of one second keep one order across the page's edge", () => {
  const same = Array.from({ length: 200 }, (_, i) => ({ ...row(i), at: 5 }))
  assert.equal(pageOf(same, { from: mark(same[120]) }).start, 120)
  assert.equal(pageOf(same, { from: mark(same[20]), to: mark(same[60]) }).stop, 61)
})

test("new below: someone else's later message, also in the same second; not yours, not an older one loaded late", () => {
  const seen = seenUpTo(rows), last = rows.at(-1)
  assert.equal(hasNewer(rows, seen, other), false)
  assert.equal(hasNewer([...rows, row(2000)], seen, other), true)
  assert.equal(hasNewer([...rows, { ...last, id: "same-second" }], seen, other), true)
  assert.equal(hasNewer([...rows, row(2000)], seen, () => true), false)
  assert.equal(hasNewer([row(-5), ...rows], seen, other), false)
})

test("a search result's message is taken once, by its own chat, when it is there", () => {
  openChatAt("bob", "x")
  assert.equal(takeChatOpenAt("eve"), "")
  assert.equal(takeChatOpenAt("bob", () => false), "")
  assert.equal(takeChatOpenAt("bob", id => id === "x"), "x")
  assert.equal(takeChatOpenAt("bob"), "")
  openChatAt("bob", "x"); openChatAt("eve") // another chat opened from its row: the first wish is over
  assert.equal(takeChatOpenAt("bob"), "")
})
