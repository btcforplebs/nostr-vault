// First-run small fixes (Logen go ee12548d, RESEARCH/NV_FIRST_RUN_WEB_2026_12_03.md): the dead index relay is gone,
// the 15 starter pictures are ours, and the sticky Continue sits in a solid bar.
import test from "node:test"
import assert from "node:assert/strict"
import { existsSync, readFileSync, statSync } from "node:fs"
import { PROFILE_RELAYS, DEFAULT_RELAYS, RECOMMENDED_RELAYS } from "../src/net/pool.js"
import { SEARCH_RELAYS } from "../src/net/search.js"
import { starterPacks } from "../src/net/new-account.js"

test("index.hzrd149.com is in no relay list", () => {
  for (const list of [PROFILE_RELAYS, SEARCH_RELAYS, DEFAULT_RELAYS, RECOMMENDED_RELAYS]) assert.ok(!list.some(u => u.includes("hzrd149")))
})

test("every starter picture is a small file on our own origin", () => {
  const people = starterPacks().flatMap(p => p.accounts)
  assert.equal(people.length, 15)
  for (const a of people) {
    assert.match(a.picture, /^\.\/starter\/[a-z0-9]+\.jpg$/, a.name)
    const f = new URL(`../public/${a.picture.slice(2)}`, import.meta.url)
    assert.ok(existsSync(f), a.picture)
    assert.ok(statSync(f).size < 16_000, `${a.picture} is small`)
  }
})

test("Fill Your Feed's Continue sits in a solid bar", () => {
  const css = readFileSync(new URL("../src/styles/onboarding.css", import.meta.url), "utf8")
  assert.match(css, /\.onboard-sticky-bar \{ position: sticky; bottom: 0;/)
  assert.match(css, /var\(--bg\) 18px/)
  const jsx = readFileSync(new URL("../src/screens/CreateAccount.jsx", import.meta.url), "utf8")
  assert.match(jsx, /<div class="onboard-sticky-bar">\s*<button type="button" class="primary onboard-main sticky"/)
})
