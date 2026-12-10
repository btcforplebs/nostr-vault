// Starred feeds (net/feed-stars.js): the picker lists at most ten starred feeds (six until 2026-12-10), then More feeds (Logen 2026-12-09).
import test from "node:test"
import assert from "node:assert/strict"
import { FEEDS, feedList, loadMenu, saveMenu, visibleFeeds } from "../src/net/feeds.js"
import { MAX_STARRED, DEFAULT_STARRED, MORE_FEEDS, MORE_FEEDS_HREF, starredIds, toggleStar, moreFeedsLink } from "../src/net/feed-stars.js"

const memStorage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), m } }
const ids = list => list.map(f => f.id)
// Every feed the web picker offers today, the readers' { id, label } as src/readers/index.js has them.
const READERS = [["byperson", "By person"], ["reels", "diVines"], ["articles", "Articles"], ["recipes", "Recipes"], ["marketplace", "Marketplace"],
  ["live", "Live"], ["polls", "Polls"], ["music", "Audio"]].map(([id, label]) => ({ id, label }))
const ALL = feedList(READERS)

test("the defaults: Following, Discover, Popular, Media, diVines, Live; everything else (Catch Up too) under More feeds", () => {
  assert.equal(MAX_STARRED, 10)
  assert.equal(MORE_FEEDS, "More feeds")
  const shown = visibleFeeds(ALL, loadMenu(memStorage()))
  assert.deepEqual(shown.map(f => f.label), ["Following", "Discover", "Popular", "Media", "diVines", "Live"])
  assert.deepEqual(ids(shown).sort(), [...DEFAULT_STARRED].sort())
  assert.ok(ALL.length > 10 && ALL.some(f => f.id === "catchup"))
})

test("someone who changed their picker before stars keeps their first ten shown feeds", () => {
  const s = memStorage()
  s.setItem("nv-feed-menu", JSON.stringify({ order: ["global", "following", "catchup"], hidden: ["popular", "discovery"] }))
  const menu = loadMenu(s)
  assert.deepEqual(ids(visibleFeeds(ALL, menu)), ["global", "hashtag", "following", "byperson", "catchup", "underrated", "media", "relays", "reels", "articles"])
  // Hidden-only (default order) counts as changed too.
  assert.deepEqual(starredIds(ALL, { order: [], hidden: ["byperson", "global"] }), ["following", "discovery", "hashtag", "popular", "catchup", "underrated", "media", "relays", "reels", "articles"])
  // Their first save writes the stars out and drops `hidden`.
  saveMenu(toggleStar(ALL, menu, "underrated"), ALL, s)
  const saved = JSON.parse(s.getItem("nv-feed-menu"))
  assert.equal(saved.hidden, undefined)
  assert.deepEqual(saved.starred, ["global", "hashtag", "following", "byperson", "catchup", "media", "relays", "reels", "articles"])
})

test("Following stays starred, even when an old menu put it eleventh", () => {
  const order = ["global", "hashtag", "popular", "catchup", "underrated", "media", "relays", "articles", "recipes", "marketplace", "following"]
  const got = starredIds(ALL, { order, hidden: [] })
  assert.equal(got.length, 10)
  assert.ok(got.includes("following"))
  assert.equal(toggleStar(ALL, {}, "following"), null)
  assert.deepEqual(starredIds(ALL, { starred: ["media"] }), ["following", "media"])
})

test("star and unstar: ten is the most; an eleventh is refused", () => {
  let menu = loadMenu(memStorage())
  for (const id of ["catchup", "global", "hashtag"]) menu = toggleStar(ALL, menu, id)
  assert.equal(starredIds(ALL, menu).length, 9)
  menu = toggleStar(ALL, menu, "polls")
  assert.deepEqual(starredIds(ALL, menu), ["following", "discovery", "global", "hashtag", "popular", "catchup", "media", "reels", "live", "polls"])
  assert.equal(toggleStar(ALL, menu, "music"), null, "full at ten")
  menu = toggleStar(ALL, menu, "live")
  assert.deepEqual(starredIds(ALL, menu), ["following", "discovery", "global", "hashtag", "popular", "catchup", "media", "reels", "polls"])
  assert.equal(toggleStar(ALL, menu, "nope"), null)
})

test("By person can be starred into the picker and unstarred out of it like any feed", () => {
  const s = memStorage()
  let menu = toggleStar(ALL, loadMenu(s), "byperson")
  saveMenu(menu, ALL, s)
  assert.deepEqual(ids(visibleFeeds(ALL, loadMenu(s))), ["following", "byperson", "discovery", "popular", "media", "reels", "live"])
  menu = toggleStar(ALL, loadMenu(s), "byperson")
  saveMenu(menu, ALL, s)
  assert.equal(ids(visibleFeeds(ALL, loadMenu(s))).includes("byperson"), false)
  assert.equal(s.getItem("nv-feed-menu"), null, "back to the defaults")
})

test("stars survive a reload and a stale star for a feed no longer offered is dropped", () => {
  const s = memStorage()
  saveMenu({ order: [], hidden: [], starred: ["following", "gone", "polls"] }, ALL, s)
  assert.deepEqual(ids(visibleFeeds(ALL, loadMenu(s))), ["following", "polls"])
  assert.deepEqual(ids(visibleFeeds(FEEDS, loadMenu(s))), ["following"])
})

test("the dock's More feeds link", () => {
  assert.ok(moreFeedsLink(MORE_FEEDS_HREF))
  assert.equal(moreFeedsLink("#/feed?feed=media"), false)
  assert.equal(moreFeedsLink(""), false)
})

test("moving a feed keeps the stars: they are written out with the new order", () => {
  const s = memStorage()
  const menu = loadMenu(s)
  const moved = { ...menu, hidden: [], starred: starredIds(ALL, menu), order: ["catchup", ...ALL.map(f => f.id).filter(id => id !== "catchup")] }
  saveMenu(moved, ALL, s)
  assert.deepEqual(ids(visibleFeeds(ALL, loadMenu(s))), ["following", "discovery", "popular", "media", "reels", "live"])
  // Without them the order alone would read as an old menu and star its first ten.
  assert.notDeepEqual(starredIds(ALL, { order: moved.order, hidden: [] }), starredIds(ALL, moved))
})
