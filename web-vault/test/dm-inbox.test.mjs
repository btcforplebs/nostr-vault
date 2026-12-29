// The Messages inbox against the iPhone's DMInboxView: one tray for Requests and a plain line about it, the empty state only when there is nothing at all, and the row polish. Source-level checks: the screen's
// hooks need a signed-in app around them.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"

const src = readFileSync(new URL("../src/screens/MessagesScreen.jsx", import.meta.url), "utf8")

test("Requests: the tray button at the top right (Logen, 2026-11-03) and one plain line, no count (Logen, 2026-12-27)", () => {
  assert.equal(src.match(/<RequestsButton /g).length, 1)
  assert.equal(src.match(/href="#\/messages\/requests"/g).length, 1)
  assert.match(src, /Messages from people outside your Web of Trust are in Requests/)
  assert.doesNotMatch(src, /\{requests\.length\}/, "never a count")
  assert.doesNotMatch(src, /Requests \(\{requests\.length\}\)/)
})

test("an empty inbox says so even with Requests waiting, and points at the tray", () => {
  assert.match(src, /showRequests \? <div class="empty"><strong>No Requests<\/strong><\/div> : \(/)
  assert.match(src, /Requests from people outside your Web of Trust are behind the tray at the top\./)
})

test("inbox row as the iPhone's: unread dot on the face, accent time, count only past 1, two-line preview", () => {
  const css = readFileSync(new URL("../src/styles/dms.css", import.meta.url), "utf8")
  assert.match(src, /\{unread > 0 && <span class="dm-dot" aria-hidden="true" \/>\}/)
  assert.match(src, /\{unread > 1 && <span class="dm-unread">/)
  assert.doesNotMatch(src, /\{unread > 0 && <span class="dm-unread">/)
  assert.match(css, /\.dm-row-last \{[^}]*-webkit-line-clamp: 2/)
  assert.match(css, /\.dm-row\.unread \.dm-time \{ color: var\(--accent-text\); \}/)
})

test("their bubbles carry their face (DMThreadView), and a stranger's picture still waits", () => {
  const conv = readFileSync(new URL("../src/screens/ConversationScreen.jsx", import.meta.url), "utf8")
  // The sender's face (in a room, net/dm-room.js, each bubble's own sender), loaded only for someone you follow.
  // ChatFace.jsx draws it as a link to their profile (test/chat-face.test.mjs).
  assert.match(conv, /<div key=\{m\.id\} data-id=\{m\.id\} class="dm-line"><ChatFace pubkey=\{m\.from\} load=\{followsPk\(m\.from\)\} \/>\{bubble\}<\/div>/)
  assert.match(conv, /return m\.from === me \? bubble :/, "your own bubbles have no face")
  assert.match(conv, /const followsPk = pk => ctx\.account\.follows\.includes\(pk\)/)
})

// B12 (Messages UX check 2026-11-18): an unread row is read as its name, message and time with the count added,
// not as just "3 unread" (an aria-label on the link replaced everything inside it).
test("inbox: an unread row's count is added for screen readers, never instead of the row", () => {
  assert.doesNotMatch(src, /aria-label=\{unread \? `\$\{unread\} unread`/)
  assert.match(src, /<PeerName id=\{c\.peer\} \/>\{unread > 0 && <span class="sr-only">, \{unread\} unread<\/span>\}/)
})
