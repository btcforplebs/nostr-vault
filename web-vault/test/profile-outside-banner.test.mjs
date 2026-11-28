// A profile of someone outside your web hides their notes and media behind a banner until Show anyway is tapped
// (Logen 2026-11-28, RESEARCH/NV_WEB_PROFILE_OUTSIDE_WEB_AUDIT.md item 7). While the web is still loading the page
// says it is checking, so notes never show and then go.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { profileVeil } from "../src/components/outside-web.js"

const read = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")

test("inside your web: the notes, banner never", () => {
  assert.equal(profileVeil({ inside: true, ready: true }), "tabs")
  assert.equal(profileVeil({ inside: true, ready: false }), "tabs", "a follow is inside before the lists are in")
})

test("outside your web: the banner, and the notes once Show anyway is tapped", () => {
  assert.equal(profileVeil({ inside: false, ready: true }), "banner")
  assert.equal(profileVeil({ inside: false, ready: true, shown: true }), "tabs")
})

test("web still loading: checking, not notes that might then go", () => {
  assert.equal(profileVeil({ inside: false, ready: false }), "checking")
  assert.equal(profileVeil({ inside: false, ready: false, shown: true }), "tabs")
})

test("blocked: neither, the blocked banner speaks", () => {
  for (const inside of [true, false]) assert.equal(profileVeil({ blocked: true, inside, ready: true, shown: true }), "none")
})

test("PersonScreen draws the tabs only through the veil, and Show anyway is per profile", () => {
  const src = read("screens/PersonScreen.jsx")
  assert.match(src, /veil === "tabs" && <ProfileTabs/)
  assert.doesNotMatch(src, /!isBlocked && <ProfileTabs/)
  assert.match(src, /veil === "banner" && <OutsideWebBanner/)
  assert.match(src, /shown: shownFor === pubkey/)
  assert.match(src, /ready: !!web\.gate\.ready/)
})

test("the gate says when the web is in: lists loaded, or no follows to wait for", () => {
  assert.match(read("components/useGateWeb.js"), /ready: !!layers \|\| !follows\.length/)
})
