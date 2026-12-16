// A3 (Messages UX check 2026-11-18): the classic chat follows new messages to the bottom only while you are there,
// or for your own just-sent one; reading older messages (or after Open more) nothing moves you.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { followsEnd } from "../src/components/chat-scroll.js"

const ME = "a".repeat(64), BOB = "b".repeat(64)

test("follows the end at the bottom, or for your own message being sent; not while reading older ones", () => {
  assert.equal(followsEnd(true, { from: BOB }, ME), true)
  assert.equal(followsEnd(false, { from: BOB }, ME), false, "theirs lands while you read older ones: you stay")
  assert.equal(followsEnd(false, { from: ME, pending: true }, ME), true, "you just sent")
  assert.equal(followsEnd(false, { from: ME }, ME), false, "an old one of yours (Open more) doesn't pull you down")
  assert.equal(followsEnd(false, undefined, ME), false)
})

test("the conversation uses it and no longer scrolls to the end on every new row", () => {
  const src = readFileSync(new URL("../src/screens/ConversationScreen.jsx", import.meta.url), "utf8")
  assert.match(src, /useChatScroll\(\{ end, thread, rows, me, key: peer \}\)/)
  assert.doesNotMatch(src, /scrollIntoView\?\.\(\{ block: "end" \}\) \}, \[rows\.length\]\)/)
  assert.match(src, /data-id=\{m\.id\}/, "each row is findable to keep the one being read in place")
})

// Logen 12-16: a group chat always ends at its newest message on open (cold, from the list, back from the voice room
// or Info), and stays there while late history and pictures grow it; scrolled up reading, nothing moves you.
test("your own group message being sent follows to the end, as a DM's does", () => {
  assert.equal(followsEnd(false, { mine: true, state: "sending" }, ME), true)
  assert.equal(followsEnd(false, { mine: true, state: "failed" }, ME), false, "a failed one doesn't pull you down")
  assert.equal(followsEnd(false, { from: BOB, mine: false }, ME), false)
})

test("the group chat uses the shared chat scroll, not a scroll on every new row", () => {
  const src = readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  assert.match(src, /useChatScroll\(\{ end, thread, rows, me: ctx\.session\.pubkey, key \}\)/)
  assert.doesNotMatch(src, /scrollIntoView\?\.\(\{ block: "end" \}\) \}, \[rows\.length\]\)/)
  assert.match(src, /<div class="dm-thread" ref=\{thread\}>/)
  assert.match(src, /<div ref=\{end\} class="dm-end" \/>/)
})

test("the rows' box drawing again opens at the end, growth keeps you there, and only a scroll up unpins", () => {
  const src = readFileSync(new URL("../src/components/chat-scroll.js", import.meta.url), "utf8")
  assert.match(src, /if \(el === box\.current\) return/, "a new box (back from the voice room / Info) is noticed")
  assert.match(src, /new ResizeObserver\(\(\) => \{ if \(atEnd\.current && box\.current === el\) toEnd\(\) \}\)/, "late pictures and history keep you at the end")
  assert.match(src, /else if \(up\) atEnd\.current = false/, "a scroll that isn't yours moving up never unpins")
  assert.match(src, /capture: true/, "a desk column's own scroll is heard")
})
