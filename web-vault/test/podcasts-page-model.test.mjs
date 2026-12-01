// Podcasts page plan 2026-12-01 + Music-style shelves (web): search, shelves and caps. The same cases as the iPhone and Android
// PodcastsPageModel tests.
import { test } from "node:test"
import assert from "node:assert/strict"
import { CAPS, byRing, capped, followsNostrEpisodes, loadable, matchesQuery, mergeRanked, mostShared, newestEpisodes } from "../src/readers/podcasts/podcasts-page-model.js"

const row = (key, ring, n, latest) => ({ key, people: { pubkeys: Array.from({ length: n }, (_, i) => `${key}${i}`), ring, latest } })

test("caps: 5 new episodes, 12 covers per shelf before Show all", () => {
  assert.deepEqual({ ...CAPS }, { newEpisodes: 5, shelf: 12 })
})

test("search: every word in some field, any case, accents ignored; empty matches all", () => {
  const f = ["Café Économie", "Jane Doe", "feeds.example.com"]
  assert.ok(matchesQuery("", f))
  assert.ok(matchesQuery("   ", f))
  assert.ok(matchesQuery("cafe", f))
  assert.ok(matchesQuery("ECONOMIE jane", f), "words may match different fields")
  assert.ok(matchesQuery("example", f), "the host counts")
  assert.equal(matchesQuery("cafe bitcoin", f), false, "every word must match")
  assert.equal(matchesQuery("x", [null, undefined]), false)
})

test("Most shared: your web first, then more people, then newest", () => {
  const a = row("a", "circle", 9, 9), b = row("b", "web", 1, 1), c = row("c", "web", 2, 1), d = row("d", "web", 2, 5)
  assert.deepEqual([a, b, c, d].sort(mostShared).map(r => r.key), ["d", "c", "b", "a"])
})

test("mergeRanked keeps each list's own order and interleaves by Most shared", () => {
  const shows = [row("s1", "web", 3, 1), row("s2", "circle", 1, 1)]
  const feeds = [row("f1", "web", 5, 1), row("f2", "web", 1, 1)]
  assert.deepEqual(mergeRanked(shows, feeds).map(r => r.key), ["f1", "s1", "f2", "s2"])
  assert.deepEqual(mergeRanked([], feeds).map(r => r.key), ["f1", "f2"])
})

test("byRing splits follows (web) from Hop 2 (circle)", () => {
  const r = byRing([row("a", "web", 1, 1), row("b", "circle", 1, 1), row("c", "web", 1, 1)])
  assert.deepEqual(r.follows.map(x => x.key), ["a", "c"])
  assert.deepEqual(r.hop2.map(x => x.key), ["b"])
})

test("loadable drops feeds this browser couldn't load, keeps the rest in order", () => {
  const rows = [{ key: "a" }, { key: "b", failed: true }, { key: "c", failed: false }]
  assert.deepEqual(loadable(rows).map(r => r.key), ["a", "c"])
})

test("follows' Nostr episodes: only ring web shows, the newest few each", () => {
  const ep = n => ({ eventId: n })
  const shows = [
    { pubkey: "w", people: { ring: "web" }, episodes: [ep(1), ep(2), ep(3), ep(4)] },
    { pubkey: "c", people: { ring: "circle" }, episodes: [ep(5)] },
    { pubkey: "x", people: { ring: "web" } },
  ]
  assert.deepEqual(followsNostrEpisodes(shows).map(x => `${x.show.pubkey}${x.ep.eventId}`), ["w1", "w2", "w3"])
  assert.equal(followsNostrEpisodes(shows, 1).length, 1)
  assert.deepEqual(followsNostrEpisodes(undefined), [])
})

test("capped shows the first n with more, or everything when open", () => {
  const l = [1, 2, 3, 4]
  assert.deepEqual(capped(l, 3, false), { shown: [1, 2, 3], more: true })
  assert.deepEqual(capped(l, 3, true), { shown: l, more: true })
  assert.deepEqual(capped(l, 4, false), { shown: l, more: false })
})

test("new episodes: newest first across shows, one per play key, undated last", () => {
  const eps = [
    { playKey: "a", published: 10, show: 1 }, { playKey: "b", published: 30 }, { playKey: "a", published: 10, show: 2 },
    { playKey: "c", published: null }, { playKey: "d", published: 20 },
  ]
  const out = newestEpisodes(eps)
  assert.deepEqual(out.map(e => e.playKey), ["b", "d", "a", "c"])
  assert.equal(out[2].show, 1, "the first copy wins")
})
