// Swipe left to reply in a web group chat (Logen ca5d3a4d): the same NIP-C7 q tag as Apple's GroupReply (#3267); a
// folded (outsider) message can't be answered until revealed, and a quote of one shows none of its words.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import { groupReplyOf, groupReplyTags, HIDDEN_QUOTE } from "../src/net/group-reply.js"

const P = "ab".repeat(32), A = "11".repeat(32), ME = "22".repeat(32)

test("groupReplyTags: q with the group relay and author, a p unless it's your own; nothing for a bad parent", () => {
  assert.deepEqual(groupReplyTags({ id: P, from: A }, "wss://g.example", ME), [["q", P, "wss://g.example", A], ["p", A]])
  assert.deepEqual(groupReplyTags({ id: P.toUpperCase(), from: ME }, "wss://g.example", ME), [["q", P, "wss://g.example", ME]])
  assert.deepEqual(groupReplyTags(null, "wss://g", ME), [])
  assert.deepEqual(groupReplyTags({ id: "nope", from: A }, "wss://g", ME), [])
  assert.deepEqual(groupReplyTags({ id: P, from: "" }, "wss://g", ME), [], "a message still sending has no author yet")
})

test("groupReplyOf: the first q naming an event id, else an e marked reply; an naddr q or a mention e is no reply", () => {
  assert.equal(groupReplyOf([["h", "g"], ["q", P, "wss://g", A]]), P)
  assert.equal(groupReplyOf([["q", "naddr1xyz"], ["q", P.toUpperCase()]]), P)
  assert.equal(groupReplyOf([["e", P, "", "reply"]]), P)
  assert.equal(groupReplyOf([["e", P, "", "mention"]]), null)
  assert.equal(groupReplyOf([["e", P]]), null)
  assert.equal(groupReplyOf(undefined), null)
})

test("the chat: only a shown, sent message takes a reply; folded rows have no swipe; a folded parent's quote is hidden", () => {
  const screen = fs.readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  assert.match(screen, /if \(fold !== FOLDS\.shown\) return <GroupFoldedRow/, "a folded row returns before any bubble")
  assert.match(screen, /onReply=\{!m\.state && m\.from && inGroup && g\.canSign \? \(\) => startReply\(m\) : null\}/)
  assert.match(screen, /hidden=\{!!parent && folds\.get\(parent\.id\) !== FOLDS\.shown\}/)
  assert.match(screen, /folds\.get\(replying\.id\) === FOLDS\.shown \? replying : null/, "folded again: the reply is dropped")
  const folded = fs.readFileSync(new URL("../src/components/GroupFoldedRow.jsx", import.meta.url), "utf8")
  assert.doesNotMatch(folded, /onReply|useSwipeReply|ReactBubble/)
  const quote = fs.readFileSync(new URL("../src/components/GroupReply.jsx", import.meta.url), "utf8")
  assert.match(quote, /hidden \? HIDDEN_QUOTE : groupReplyLine\(parent\.text\)/)
  assert.equal(HIDDEN_QUOTE, "Hidden: from outside your web", "Apple GroupWebFold.quoteLine")
})
