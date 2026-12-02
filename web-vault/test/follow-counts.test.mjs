// The list behind a profile's two numbers (Logen 2026-12-02, 098b4597: "correct the popup for the following/follower
// list"), with the header's own numbers and words (Logen 8bc5402e: "in web of trust" / "in network").
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { followersEmptyText, showingLine, tabTitle } from "../src/components/follow-counts.js"
import { VERTEX_PUBKEY, keptVertexAnswer, forgetVertex, fetchVertexFollowers, vertexReply, TOP_LIMIT } from "../src/net/vertex.js"

const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
const T = "a".repeat(64), REQ = "f".repeat(64), k = i => i.toString(16).padStart(64, "0")

test("the popup line: only when it lists fewer rows than the number it was opened from", () => {
  assert.equal(showingLine(100, { n: 1300, text: "1.3k" }), "Showing 100 of 1.3k")
  assert.equal(showingLine(123, { n: 123, text: "123" }), "")
  assert.equal(showingLine(0, { n: 494, text: "494+" }), "", "no rows: the tab's empty line instead")
  assert.equal(showingLine(5, { n: null, text: "—" }), "")
})

test("tab titles are the header's words", () => {
  assert.equal(tabTitle("in web of trust"), "In web of trust")
  assert.equal(tabTitle("in network"), "In network")
})

test("the follower tab says why it is empty", () => {
  assert.match(followersEmptyText({ vertexOn: false }), /Settings › Appearance/)
  assert.match(followersEmptyText({ vertexOn: true, localKey: false }), /key kept in this browser/)
  assert.equal(followersEmptyText({ vertexOn: true, localKey: true, asked: false }), "Asking Vertex…")
})

test("Vertex's 6312: the top followers after the profile, at most 100, only hex keys, never the profile", () => {
  const rows = [{ pubkey: T, rank: 1, follows: 790, followers: 2754 }, ...Array.from({ length: 120 }, (_, i) => ({ pubkey: k(i + 1), rank: 0.1 })), { pubkey: "nope" }, { pubkey: T }]
  const r = vertexReply({ kind: 6312, pubkey: VERTEX_PUBKEY, tags: [["e", REQ]], content: JSON.stringify(rows) }, REQ, T)
  assert.equal(r.followers, 2754)
  assert.equal(r.follows, 790)
  assert.equal(r.top.length, TOP_LIMIT)
  assert.equal(r.top[0], k(1))
  assert.ok(!r.top.includes(T))
})

test("the kept answer carries the top followers for the popup", async () => {
  forgetVertex()
  const content = JSON.stringify([{ pubkey: T, follows: 9, followers: 30 }, { pubkey: k(5) }])
  const relay = { subscribe: (f, { onevent }) => { setTimeout(() => onevent({ kind: 6312, pubkey: VERTEX_PUBKEY, tags: [["e", REQ]], content }), 0); return { close() {} } }, publish: async () => {} }
  const signer = { method: "local", signEvent: async t => ({ ...t, id: REQ, pubkey: "e".repeat(64), sig: "0" }) }
  assert.equal(await fetchVertexFollowers(T, signer, { enabled: () => true, ensure: async () => relay, verify: () => true }), 30)
  assert.deepEqual(keptVertexAnswer(T), { followers: 30, follows: 9, top: [k(5)] })
})

test("each header number opens the popup on its tab, and the tabs carry the header's numbers", () => {
  const header = read("src/components/ProfileHeader.jsx")
  assert.match(header, /onClick=\{\(\) => setListing\("following"\)\}><b>\{counts\.following\.text\}<\/b> Following<\/button>/)
  assert.match(header, /onClick=\{\(\) => setListing\("followers"\)\}><b>\{label\.n\}<\/b> \{label\.words\}<\/button>/)
  assert.match(header, /followers: \{ n: vertex \? total : followers\.n, text: label\.n, words: label\.words \}/)
  const popup = read("src/components/FollowListPopup.jsx")
  assert.match(popup, /\["followers", tabTitle\(counts\.followers\.words\)\]/)
  assert.match(popup, /\{label\} <b>\{counts\[id\]\.text\}<\/b>/)
  // The Following list is exactly the people the number counts.
  assert.match(read("src/screens/ProfileScreen.jsx"), /follows=\{account\.follows\.filter\(pk => web\.inside\(pk\)\)\.length\} followsList=\{account\.follows\.filter\(pk => web\.inside\(pk\)\)\}/)
  assert.match(read("src/screens/PersonScreen.jsx"), /followsList=\{lists\?\.contacts \? followsOf\(lists\.contacts\)\.filter\(pk => web\.inside\(pk\)\) : null\}/)
})

test("the Following tab: 'not following anyone' for a read, empty list; 'hasn't been read' only when unread", async () => {
  const { followingEmptyText } = await import("../src/components/follow-counts.js")
  assert.equal(followingEmptyText([]), "Not following anyone.")
  assert.equal(followingEmptyText(null), "Their follow list hasn't been read yet.")
  assert.equal(followingEmptyText(undefined), "Their follow list hasn't been read yet.")
  const popup = read("src/components/FollowListPopup.jsx"), header = read("src/components/ProfileHeader.jsx")
  assert.match(popup, /followingEmptyText\(following\)/)
  assert.match(header, /following=\{followsList\}/, "an unread list reaches the popup as null, not as []")
  assert.doesNotMatch(popup, /following = \[\]/)
})
