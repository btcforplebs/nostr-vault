// Starred feeds (net/feed-stars.js): the picker lists at most six starred feeds, then More feeds (Logen 2026-12-09).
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
  assert.equal(MAX_STARRED, 6)
  assert.equal(MORE_FEEDS, "More feeds")
  const shown = visibleFeeds(ALL, loadMenu(memStorage()))
  assert.deepEqual(shown.map(f => f.label), ["Following", "Discover", "Popular", "Media", "diVines", "Live"])
  assert.deepEqual(ids(shown).sort(), [...DEFAULT_STARRED].sort())
  assert.ok(ALL.length > 6 && ALL.some(f => f.id === "catchup"))
})

test("someone who changed their picker before stars keeps their first six shown feeds", () => {
  const s = memStorage()
  s.setItem("nv-feed-menu", JSON.stringify({ order: ["global", "following", "catchup"], hidden: ["popular", "discovery"] }))
  const menu = loadMenu(s)
  assert.deepEqual(ids(visibleFeeds(ALL, menu)), ["global", "hashtag", "following", "byperson", "catchup", "underrated"])
  // Hidden-only (default order) counts as changed too.
  assert.deepEqual(starredIds(ALL, { order: [], hidden: ["byperson", "global"] }), ["following", "discovery", "hashtag", "popular", "catchup", "underrated"])
  // Their first save writes the stars out and drops `hidden`.
  saveMenu(toggleStar(ALL, menu, "underrated"), ALL, s)
  const saved = JSON.parse(s.getItem("nv-feed-menu"))
  assert.equal(saved.hidden, undefined)
  assert.deepEqual(saved.starred, ["global", "hashtag", "following", "byperson", "catchup"])
})

test("Following stays starred, even when an old menu put it seventh", () => {
  const order = ["global", "hashtag", "popular", "catchup", "underrated", "media", "following"]
  const got = starredIds(ALL, { order, hidden: [] })
  assert.equal(got.length, 6)
  assert.ok(got.includes("following"))
  assert.equal(toggleStar(ALL, {}, "following"), null)
  assert.deepEqual(starredIds(ALL, { starred: ["media"] }), ["following", "media"])
})

test("star and unstar: six is the most; a seventh is refused", () => {
  let menu = loadMenu(memStorage())
  assert.equal(toggleStar(ALL, menu, "catchup"), null, "full at the defaults")
  menu = toggleStar(ALL, menu, "live")
  assert.deepEqual(starredIds(ALL, menu), ["following", "discovery", "popular", "media", "reels"])
  menu = toggleStar(ALL, menu, "catchup")
  assert.deepEqual(starredIds(ALL, menu), ["following", "discovery", "popular", "catchup", "media", "reels"])
  assert.equal(toggleStar(ALL, menu, "polls"), null)
  assert.equal(toggleStar(ALL, menu, "nope"), null)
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
  // Without them the order alone would read as an old menu and star its first six.
  assert.notDeepEqual(starredIds(ALL, { order: moved.order, hidden: [] }), starredIds(ALL, moved))
})
