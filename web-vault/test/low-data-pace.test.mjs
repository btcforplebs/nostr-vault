// Low data slows background work (plan §2.7): the live batch, the feed's fresh window, the block-list recheck.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
const { paced } = await import("../src/net/low-data.js")
const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("paced: the normal pace unless Low data is on", () => {
  assert.equal(paced(1500, 10_000), 1500) // no switch, no connection info: off
  assert.match(src("net/feed-live.js"), /batchMs = paced\(LIVE_BATCH_MS, LIVE_BATCH_LOW_MS\)/)
  assert.match(src("net/feed-synced.js"), /now - s\.at < paced\(FRESH_MS, FRESH_LOW_MS\)/)
  assert.match(src("net/blocks.js"), /paced\(RECHECK_MS, RECHECK_LOW_MS\)/)
  assert.match(src("components/small-image.js"), /rootMargin: paced\("800px", "200px"\)/)
})
