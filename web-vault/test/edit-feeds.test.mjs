// Edit Feeds (components/EditFeeds.jsx, net/feeds.js): the picker's order and hidden feeds, as the iPhone's
// FeedMenuOrder (Models/FeedLayoutMode.swift) and its FeedLayoutModeTests.
import test from "node:test"
import assert from "node:assert/strict"
import { FEEDS, menuOrder, loadMenu, saveMenu, menuFeeds, visibleFeeds, moveItem, loadChoice } from "../src/net/feeds.js"

const memStorage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), m } }
const ids = list => list.map(f => f.id)

test("a saved order keeps its order, drops feeds no longer offered and duplicates", () => {
  assert.deepEqual(menuOrder(["media", "global", "gone", "media", "following", "discovery", "hashtag", "popular"], ids(FEEDS)),
    ["media", "relays", "global", "following", "discovery", "hashtag", "popular", "catchup", "underrated"])
})

test("a feed the saved order doesn't know goes in after its default neighbour, or first", () => {
  const defaults = ["following", "global", "hashtag", "popular", "media", "articles"]
  assert.deepEqual(menuOrder(["media", "following", "global", "hashtag", "popular"], defaults),
    ["media", "articles", "following", "global", "hashtag", "popular"])
  assert.deepEqual(menuOrder(["global", "hashtag"], ["following", "global", "hashtag"]), ["following", "global", "hashtag"])
  assert.deepEqual(menuOrder([], ids(FEEDS)), ids(FEEDS))
})

test("nothing saved, or junk, means the default order and the default stars", () => {
  const s = memStorage()
  const none = { order: [], hidden: [], starred: null }
  assert.deepEqual(loadMenu(s), none)
  s.setItem("nv-feed-menu", "{not json")
  assert.deepEqual(loadMenu(s), none)
  s.setItem("nv-feed-menu", JSON.stringify({ order: "media", hidden: [3, "popular"], starred: "x" }))
  assert.deepEqual(loadMenu(s), { order: [], hidden: ["popular"], starred: null })
  s.setItem("nv-feed-menu", JSON.stringify({ starred: ["media", 4] }))
  assert.deepEqual(loadMenu(s).starred, ["media"])
  assert.deepEqual(ids(visibleFeeds(FEEDS, loadMenu(memStorage()))), ["following", "discovery", "popular", "media"])
})

test("reordering is saved and shapes the picker; Following stays starred", () => {
  const s = memStorage()
  const order = moveItem(ids(FEEDS), ids(FEEDS).indexOf("media"), 0) // Media to the top
  saveMenu({ order, hidden: [], starred: ["media", "popular", "global"] }, FEEDS, s)
  const menu = loadMenu(s)
  assert.deepEqual(menu.order, ["media", "following", "discovery", "global", "hashtag", "popular", "catchup", "underrated", "relays"])
  assert.deepEqual(menu.starred, ["media", "following", "global", "popular"])
  assert.deepEqual(ids(visibleFeeds(FEEDS, menu)), ["media", "following", "global", "popular"])
  assert.deepEqual(menuFeeds(FEEDS, { order: [], hidden: ["following"] })[0], { id: "following", label: "Following", shown: true })
  assert.equal(visibleFeeds(FEEDS, menu)[0].shown, undefined)
})

test("Reset to Default saves nothing, so feeds added later keep their default place", () => {
  const s = memStorage()
  saveMenu({ order: ["global", "following"], hidden: [], starred: ["global"] }, FEEDS, s)
  assert.ok(s.m.has("nv-feed-menu"))
  saveMenu({ order: [], hidden: [], starred: null }, FEEDS, s)
  assert.equal(s.m.has("nv-feed-menu"), false)
  saveMenu({ order: ids(FEEDS), hidden: [], starred: ["global"] }, FEEDS, s)
  assert.deepEqual(JSON.parse(s.getItem("nv-feed-menu")), { order: [], starred: ["following", "global"] })
})

test("a saved feed opens again even when it isn't starred (it is under More feeds)", () => {
  const s = memStorage()
  s.setItem("nv-feed", JSON.stringify({ mode: "catchup" }))
  assert.equal(loadChoice(s, FEEDS).mode, "catchup")
  s.setItem("nv-feed", JSON.stringify({ mode: "gone" }))
  assert.equal(loadChoice(s, FEEDS).mode, "following")
})

test("Discover, new in this version, joins a saved order after Following", () => {
  assert.deepEqual(menuOrder(["media", "following", "global", "hashtag", "popular"], ids(FEEDS)),
    ["media", "relays", "following", "discovery", "global", "hashtag", "popular", "catchup", "underrated"])
})

test("Catch Up and Underrated, new in this version, join a saved order right after Popular", () => {
  assert.deepEqual(menuOrder(["popular", "following", "discovery", "global", "hashtag", "media"], ids(FEEDS)),
    ["popular", "catchup", "underrated", "following", "discovery", "global", "hashtag", "media", "relays"])
})

test("Relays, new in this version (where diVines was), joins a saved order right after Media", () => {
  const got = menuOrder(["following", "media", "global"], ids(FEEDS))
  assert.equal(got.indexOf("relays"), got.indexOf("media") + 1)
})

test("moveItem moves one item up or down", () => {
  assert.deepEqual(moveItem(["a", "b", "c"], 2, 0), ["c", "a", "b"])
  assert.deepEqual(moveItem(["a", "b", "c"], 0, 1), ["b", "a", "c"])
})
