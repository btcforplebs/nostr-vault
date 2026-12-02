// The profile's Followers as one number (Logen 2026-12-02): "N in web of trust" with Follower Counts from Vertex off,
// "M in network" with it on. The "N in your web · M total" pair and its tap line are gone.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { followersLabel } from "../src/components/outside-web.js"
import { mineAnswer } from "../src/napplet/reader-mine.js"

const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")

test("Vertex off: N in web of trust, + while partial, a dash until counted; the total isn't shown", () => {
  assert.deepEqual(followersLabel({ inWeb: 494, total: 1500 }), { n: "494", words: "in web of trust" })
  assert.deepEqual(followersLabel({ inWeb: 494, total: 1500, partial: true }), { n: "494+", words: "in web of trust" })
  assert.deepEqual(followersLabel({ inWeb: 1200, fmt: n => `${n / 1000}k` }), { n: "1.2k", words: "in web of trust" })
  assert.deepEqual(followersLabel(), { n: "—", words: "in web of trust" })
})

test("Vertex on: M in network, a dash until counted; the in-web count isn't shown", () => {
  assert.deepEqual(followersLabel({ inWeb: 494, total: 1500, vertex: true, partial: true }), { n: "1500", words: "in network" })
  assert.deepEqual(followersLabel({ inWeb: 494, vertex: true }), { n: "—", words: "in network" })
})

test("the site header and the Reader card draw two numbers: Following and one Followers number, no tap line", () => {
  const header = read("src/components/ProfileHeader.jsx")
  assert.match(header, /<b>\{label\.n\}<\/b> \{label\.words\}<\/button>/, "a button now: it opens the list (FollowListPopup)")
  assert.match(header, /followersLabel\(\{ inWeb: followers\.n, total, vertex, partial: !webReady \|\| !followers\.done/)
  assert.match(header, /if \(!vertex \|\| totalSettled\(pk\)\) return/, "the total is asked only with Vertex on")
  assert.doesNotMatch(header, /total`|FOLLOWERS_NOTE|followers-why|aria-expanded/)
  for (const s of ["src/screens/ProfileScreen.jsx", "src/screens/PersonScreen.jsx"]) assert.match(read(s), /webReady=\{!!web\.gate\?\.ready\}/, s)
  const card = read("napplets/reader/index.html")
  assert.match(card, /" in network"/)
  assert.match(card, /" in web of trust"/)
  assert.doesNotMatch(card, /total`|followersWhy|followers-why|in your web\$\{/)
})

test("the Reader card is handed the total, whether the in-web count is partial, and the Vertex setting", () => {
  const a = mineAnswer({ me: "p", npub: "n", followers: 494, followersTotal: 1500, followersPartial: true, followersVertex: true })
  assert.equal(a.followersTotal, 1500)
  assert.equal(a.followersPartial, true)
  assert.equal(a.followersVertex, true)
  const b = mineAnswer({ me: "p", npub: "n", followers: 494, followersTotal: "1500" })
  assert.equal(b.followersTotal, null, "only an integer total")
  assert.equal(b.followersPartial, false)
  assert.equal(b.followersVertex, false)
  assert.match(read("src/napplet/ReaderPane.jsx"), /if \(vertexLookups\(\) && !askedTotal && !totalSettled\(me\)\)/, "the total is asked only with Vertex on")
})
