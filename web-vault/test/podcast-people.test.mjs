// The "Podcasters to follow" ranking: the shared cases of RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §6, which the
// iPhone and Android twins pin too.
import { test } from "node:test"
import assert from "node:assert/strict"
import { PEOPLE_CAP, podcastPeople } from "../src/readers/podcasts/podcast-people.js"

const pk = c => c.repeat(64)
const A = pk("a"), B = pk("b"), C = pk("c"), D = pk("d"), E = pk("e")
const show = (sharers = [], signer = null, hosts = []) => ({ sharers, signer, hosts })
const keys = r => r.map(p => p.pubkey)

test("1: the same key in upper and lower case is one person, lowercase", () => {
  const r = podcastPeople([show([A.toUpperCase()]), show([A]), show([B])])
  assert.deepEqual(r, [{ pubkey: A, shows: 2 }, { pubkey: B, shows: 1 }])
})

test("2: sharer, signer and host of the same show counts as one show", () => {
  const r = podcastPeople([show([A], A, [A]), show([B])])
  assert.deepEqual(r, [{ pubkey: A, shows: 1 }, { pubkey: B, shows: 1 }])
})

test("3: you, your follows and blocked people are left out", () => {
  const r = podcastPeople([show([A, B, C, D, E])], { me: A, follows: [B], blocked: [C.toUpperCase()] })
  assert.deepEqual(keys(r), [D, E])
})

test("4: most shows first", () => {
  const r = podcastPeople([show([A, B, C]), show([A, C]), show([A])])
  assert.deepEqual(r, [{ pubkey: A, shows: 3 }, { pubkey: C, shows: 2 }, { pubkey: B, shows: 1 }])
})

test("5: ties keep first-seen order: show order, then sharers, signer, hosts", () => {
  assert.deepEqual(keys(podcastPeople([show([C], B, [A])])), [C, B, A])
  assert.deepEqual(keys(podcastPeople([show([B]), show([A])])), [B, A])
})

test("6: fewer than two people left hides the shelf", () => {
  assert.deepEqual(podcastPeople([show([A])]), [])
  assert.deepEqual(podcastPeople([show([A, B])], { follows: [B] }), [])
  assert.deepEqual(podcastPeople([]), [])
  assert.deepEqual(podcastPeople(undefined), [])
})

test("7: at most the cap (20 by default)", () => {
  assert.equal(PEOPLE_CAP, 20)
  const many = Array.from({ length: 25 }, (_, i) => i.toString(16).padStart(64, "0"))
  assert.equal(podcastPeople([show(many)]).length, 20)
  assert.deepEqual(keys(podcastPeople([show(many)], { cap: 3 })), many.slice(0, 3))
})

test("8: anything not a 64-hex key is dropped", () => {
  const r = podcastPeople([show(["", "npub1abc", "abc", null, A, B], "zz".repeat(32))])
  assert.deepEqual(keys(r), [A, B])
})

// Logen 2026-12-01: no filter menu on the page, Mentioned gone, "Share my shows" only in Settings.
test("the page has no filter menu or Mentioned, and Share my shows lives only in Settings › Privacy", async () => {
  const { readFileSync, readdirSync } = await import("node:fs")
  const dir = new URL("../src/readers/podcasts/", import.meta.url)
  const page = readdirSync(dir).filter(f => /\.jsx?$/.test(f)).map(f => [f, readFileSync(new URL(f, dir), "utf8")])
  assert.ok(page.length > 10, "read the podcasts folder")
  for (const [f, src] of page) {
    assert.doesNotMatch(src, /Share my shows<|PodcastsFilterMenu|"Mentioned"/, f)
  }
  const tab = readFileSync(new URL("PodcastsTab.jsx", dir), "utf8")
  for (const shelf of ["PodcastDiscoverySections", "PodcastNewEpisodes", "PodcastMyShows"]) assert.match(tab, new RegExp(`<${shelf} `))
  const privacy = readFileSync(new URL("../src/screens/settings/PodcastSharingSection.jsx", import.meta.url), "utf8")
  assert.match(privacy, /Share my shows</)
  assert.match(readFileSync(new URL("../src/screens/settings/PrivacyPage.jsx", import.meta.url), "utf8"), /<PodcastSharingSection /)
})
