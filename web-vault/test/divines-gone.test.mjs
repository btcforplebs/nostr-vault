// The diVines feed went (2026-12-08; the Relays feed takes its place): no reader, no composer, no tile, no pin, no
// saved scope left behind.
import { test } from "node:test"
import assert from "node:assert/strict"
import { existsSync, readFileSync } from "node:fs"

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")
const memStorage = (init = {}) => {
  const m = new Map(Object.entries(init))
  return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), has: k => m.has(k) }
}

test("a synced reels pin drops out of the layout; other feed pins stay", async () => {
  const { normalizePins, RETIRED_FEEDS } = await import("../src/desktop/rail/rail-favs.js")
  assert.ok(RETIRED_FEEDS.has("reels"))
  const pins = normalizePins([{ type: "feed", id: "reels" }, { type: "feed", id: "Reels" }, { type: "feed", id: "polls" }])
  assert.ok(!pins.some(p => p.type === "feed" && p.id === "reels"))
  assert.ok(pins.some(p => p.type === "feed" && p.id === "polls"))
})

test("the diVines scope key is removed; other feed keys are left alone", async () => {
  const { dropRetiredKeys } = await import("../src/net/feeds.js")
  const s = memStorage({ "nv-reels-scope": "global", "nv-feed": "{}" })
  dropRetiredKeys(s)
  assert.equal(s.has("nv-reels-scope"), false)
  assert.equal(s.has("nv-feed"), true)
})

test("no reels reader, picker entry, icon, rail name, tile or divine compose type", async () => {
  const { FEED_ORDER } = await import("../src/net/feeds.js")
  assert.ok(!FEED_ORDER.includes("reels"))
  assert.doesNotMatch(src("readers/index.js"), /reels|Reels/)
  assert.doesNotMatch(src("components/FeedPickerMenu.jsx"), /\breels:/)
  assert.doesNotMatch(src("desktop/rail/RailFavs.jsx"), /\breels:/)
  assert.doesNotMatch(src("net/feed-dashboard.js"), /34236|"reels"/)
  assert.doesNotMatch(src("screens/compose/compose-types.js"), /"divine"/)
  for (const f of ["readers/ReelsScreen.jsx", "readers/ReelPage.jsx", "readers/reels.js", "screens/compose/DivineCompose.jsx",
    "screens/compose/divine.js", "styles/reels.css", "styles/divine-compose.css"]) assert.ok(!existsSync(new URL(`../src/${f}`, import.meta.url)), f)
})
