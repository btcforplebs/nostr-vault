// At the top of the Feed with Auto-load on, the "New Posts" pill never shows: new posts just land at the top (Logen
// 2026-11-28). Scrolled down or Auto-load off, the pill works as before. components/feed-stay.js holdBehindPill.
import test from "node:test"
import assert from "node:assert/strict"
import { holdBehindPill, AT_TOP_PX } from "../src/components/feed-stay.js"

const TOP = 0, SCROLLED = AT_TOP_PX + 400

for (const postOpen of [false, true]) {
  const o = postOpen ? " (post open in place)" : ""
  test(`top + Auto-load on: no pill, posts go in${o}`, () => {
    assert.equal(holdBehindPill({ autoLoad: true, scrollTop: TOP, postOpen }), false)
    assert.equal(holdBehindPill({ autoLoad: true, scrollTop: AT_TOP_PX - 1, postOpen }), false)
  })
  test(`top + Auto-load off: pill${o}`, () => {
    assert.equal(holdBehindPill({ autoLoad: false, scrollTop: TOP, postOpen }), true)
  })
  test(`scrolled + Auto-load off: pill${o}`, () => {
    assert.equal(holdBehindPill({ autoLoad: false, scrollTop: SCROLLED, postOpen }), true)
  })
}

test("scrolled + Auto-load on: as before — pill only while a post is open in place", () => {
  assert.equal(holdBehindPill({ autoLoad: true, scrollTop: SCROLLED, postOpen: true }), true)
  assert.equal(holdBehindPill({ autoLoad: true, scrollTop: SCROLLED, postOpen: false }), false)
  assert.equal(holdBehindPill({ autoLoad: true, scrollTop: AT_TOP_PX, postOpen: true }), true)
})
