// A first feed that can't sync: falls back to the default relays, tries again by itself, one Try again, and the tour
// waits for notes (RESEARCH/NV_FIRST_RUN_WEB_2026_12_03.md Break B, Logen go ee12548d).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { reachableRead, shouldRetryFeed, feedRetryWait, FEED_RETRY_MS } from "../src/net/feed-fallback.js"
import { syncFeed } from "../src/net/sync.js"
import { DEFAULT_RELAYS } from "../src/net/pool.js"
import { feedShown, markFeedShown, onFeedShown, _resetFeedShown } from "../src/net/feed-shown.js"

const MINE = ["wss://relay.primal.net", "wss://relay.btcforplebs.com"]
const reachOnly = up => urls => urls.some(u => up.includes(u)) ? Promise.resolve() : Promise.reject(new Error("down"))

test("own relays up: only those are read", async () => {
  assert.deepEqual(await reachableRead(MINE, reachOnly(MINE)), MINE)
})

test("own relays down, a default up: the defaults join (own ones stay, in case they come up)", async () => {
  const read = await reachableRead(MINE, reachOnly(["wss://relay.snort.social"]))
  assert.deepEqual(read, [...MINE, ...DEFAULT_RELAYS.filter(u => !MINE.includes(u))])
  assert.ok(read.includes("wss://relay.snort.social"))
})

test("nothing up: still 'no relay reachable'", async () => {
  await assert.rejects(reachableRead(MINE, reachOnly([])), /no relay reachable/)
  await assert.rejects(reachableRead(DEFAULT_RELAYS, reachOnly([])), /no relay reachable/, "the defaults alone: nothing to add")
})

test("syncFeed reads from the defaults when the account's own relays are down", async () => {
  const asked = new Set()
  const vault = { feed: { query: async () => [], event: async () => true } }
  await syncFeed(vault, ["c".repeat(64)], MINE, {
    reach: reachOnly(["wss://relay.snort.social"]),
    query: async ([url]) => { asked.add(url); return [] },
  })
  assert.ok(asked.has("wss://relay.snort.social"), "the default relay was read")
})

test("an empty feed after a failed sync tries again on a backoff; a working or non-empty one doesn't", () => {
  assert.equal(shouldRetryFeed({ failed: { n: 1 }, have: 0, follows: 5 }), true)
  assert.equal(shouldRetryFeed({ failed: null, have: 0, follows: 5 }), false)
  assert.equal(shouldRetryFeed({ failed: { n: 1 }, have: 3, follows: 5 }), false)
  assert.equal(shouldRetryFeed({ failed: { n: 1 }, have: 0, follows: 0 }), false)
  assert.equal(feedRetryWait(0), FEED_RETRY_MS[0])
  assert.equal(feedRetryWait(99), FEED_RETRY_MS.at(-1))
  assert.ok(FEED_RETRY_MS[0] <= 5000, "the first retry is quick")
})

test("the feed screen retries, shows one Try again, and marks notes shown; the tour waits for them", () => {
  const feed = readFileSync(new URL("../src/screens/FeedScreen.jsx", import.meta.url), "utf8")
  assert.match(feed, /useFeedRetry\(\{ failed/)
  assert.match(feed, /<FeedFailedEmpty onRetry=/)
  assert.match(feed, /markFeedShown\(\)/)
  assert.doesNotMatch(feed, /say\(`Sync failed \(\$\{e\?\.message \?\? e\}\): showing your saved feed`\)/, "the bare error line is gone from an empty feed")
  const retry = readFileSync(new URL("../src/components/FeedRetry.jsx", import.meta.url), "utf8")
  assert.equal((retry.match(/Try again</g) ?? []).length, 1, "one Try again")
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /\{tour && notesShown && <WelcomeTour/)
  const desk = readFileSync(new URL("../src/desktop/DesktopShell.jsx", import.meta.url), "utf8")
  assert.match(desk, /if \(napplets\) markFeedShown\(\)/, "the Reader napplet's desktop feed doesn't hold the tour")
})

test("notes shown is a one-way signal", () => {
  _resetFeedShown()
  let n = 0
  onFeedShown(() => n++)
  assert.equal(feedShown(), false)
  markFeedShown(); markFeedShown()
  assert.equal(n, 1)
  onFeedShown(() => n++)
  assert.equal(n, 2, "a late listener hears it at once")
})
