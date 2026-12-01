// The profile's Followers as "N in your web · M total" (Logen 2026-12-01, Tidy's note in nv-research: binsky saw 494
// here against ~1,500 elsewhere). The in-web count stays the number; the total is beside it, and a tap says why.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { FOLLOWERS_NOTE, followersLabel } from "../src/components/outside-web.js"
import { mineAnswer } from "../src/napplet/reader-mine.js"

const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
const NOTE = "Only people in your web of trust are counted, so bots and spam are left out."

test("label: N in your web with + while partial, M total beside it", () => {
  assert.deepEqual(followersLabel({ inWeb: 494, total: 1500 }), { inWeb: "494", total: "1500" })
  assert.deepEqual(followersLabel({ inWeb: 494, total: 1500, partial: true }), { inWeb: "494+", total: "1500" })
  assert.deepEqual(followersLabel({ inWeb: 1200, total: 4500, fmt: n => `${n / 1000}k` }), { inWeb: "1.2k", total: "4.5k" })
})

test("label: M hidden when no relay counted it, N a dash until counted, M never below N", () => {
  assert.deepEqual(followersLabel({ inWeb: 494, total: null }), { inWeb: "494", total: "" })
  assert.deepEqual(followersLabel({ inWeb: 494 }), { inWeb: "494", total: "" })
  assert.deepEqual(followersLabel({ inWeb: null, total: 1500, partial: true }), { inWeb: "—", total: "1500" })
  assert.deepEqual(followersLabel({ inWeb: 600, total: 500 }), { inWeb: "600", total: "600" })
  assert.deepEqual(followersLabel(), { inWeb: "—", total: "" })
})

test("the note is the Apple and Android sentence, on the site header and the Reader card", () => {
  assert.equal(FOLLOWERS_NOTE, NOTE)
  const header = read("src/components/ProfileHeader.jsx")
  assert.match(header, /FOLLOWERS_NOTE/)
  assert.match(header, / in your web\{label\.total && ` · \$\{label\.total\} total`\}/)
  assert.match(header, /partial: !webReady \|\| !followers\.done/)
  assert.doesNotMatch(header, /<\/b> Followers</, "the old bare Followers label is gone")
  for (const s of ["src/screens/ProfileScreen.jsx", "src/screens/PersonScreen.jsx"]) assert.match(read(s), /webReady=\{!!web\.gate\?\.ready\}/, s)
  const card = read("napplets/reader/index.html")
  assert.ok(card.includes(NOTE), "Reader card note")
  assert.match(card, / in your web\$\{total == null \? "" : ` · \$\{num\(total\)\} total`\}/)
})

test("the Reader card is handed the total and whether the in-web count is partial", () => {
  const a = mineAnswer({ me: "p", npub: "n", followers: 494, followersTotal: 1500, followersPartial: true })
  assert.equal(a.followersTotal, 1500)
  assert.equal(a.followersPartial, true)
  const b = mineAnswer({ me: "p", npub: "n", followers: 494, followersTotal: "1500" })
  assert.equal(b.followersTotal, null, "only an integer total")
  assert.equal(b.followersPartial, false)
})
