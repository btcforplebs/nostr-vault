// Audio plan B4 (web): NIP-73 podcast IDs. Twin of Android PodcastIdTest.kt / iPhone PodcastIDTests.swift.
import { test } from "node:test"
import assert from "node:assert/strict"
import { createHash } from "node:crypto"
import {
  episodeId, feedGuid, podcastIdFromValue, podcastIdsInTags, podcastKind, podcastRootTags, podcastTags, publisherId,
  sameId, sha1, showId,
} from "../src/readers/podcasts/podcast-id.js"

test("feed GUIDs match the two pairs the namespace's guid.md gives", () => {
  assert.equal(feedGuid("mp3s.nashownotes.com/pc20rss.xml"), "917393e3-1b1e-5cef-ace4-edaa54e1f810")
  assert.equal(feedGuid("podnews.net/rss"), "9b024349-ccf0-5f69-a609-6b82873eab3c")
})

test("feed GUIDs ignore the scheme and trailing slashes", () => {
  const g = "9b024349-ccf0-5f69-a609-6b82873eab3c"
  assert.equal(feedGuid("https://podnews.net/rss"), g)
  assert.equal(feedGuid("http://podnews.net/rss//"), g)
  assert.equal(feedGuid(" https://podnews.net/rss/ \n"), g)
})

test("sha1 matches Node's for empty, short, block-edge and long input", () => {
  for (const s of ["", "abc", "a".repeat(55), "a".repeat(56), "a".repeat(64), "ü".repeat(500)]) {
    const bytes = [...new TextEncoder().encode(s)]
    assert.equal(Buffer.from(sha1(bytes)).toString("hex"), createHash("sha1").update(Buffer.from(bytes)).digest("hex"), s.slice(0, 8))
  }
})

test("tags and NIP-22 root tags", () => {
  const ep = episodeId("https://bowlafterbowl.com/episodes/episode-468/")
  assert.deepEqual(podcastTags(ep, "https://fountain.fm/episode/x"), [
    ["i", "podcast:item:guid:https://bowlafterbowl.com/episodes/episode-468/", "https://fountain.fm/episode/x"],
    ["k", "podcast:item:guid"],
  ])
  assert.deepEqual(podcastRootTags(ep), [["I", "podcast:item:guid:https://bowlafterbowl.com/episodes/episode-468/"], ["K", "podcast:item:guid"]])
  assert.deepEqual(podcastTags(showId("abc")), [["i", "podcast:guid:abc"], ["k", "podcast:guid"]])
  assert.equal(podcastKind(publisherId("p")), "podcast:publisher:guid")
})

test("each prefix reads; empty or foreign values don't; GUIDs compare exactly", () => {
  assert.deepEqual(podcastIdFromValue("podcast:guid:abc"), showId("abc"))
  assert.deepEqual(podcastIdFromValue("podcast:item:guid:abc"), episodeId("abc"))
  assert.deepEqual(podcastIdFromValue("podcast:publisher:guid:abc"), publisherId("abc"))
  assert.equal(podcastIdFromValue("podcast:item:guid:"), null)
  assert.equal(podcastIdFromValue("isbn:9780765382030"), null)
  assert.equal(sameId(podcastIdFromValue("podcast:item:guid:ABC"), podcastIdFromValue("podcast:item:guid:abc")), false)
})

test("a Fountain note's i tags: order and hints kept, repeats and junk dropped", () => {
  const all = podcastIdsInTags([
    ["i", "podcast:item:guid:e1", "https://fountain.fm/episode/E"], ["k", "podcast:item:guid"], ["i", "podcast:guid:s1", ""],
    ["i", "podcast:item:guid:e1"], ["I", "podcast:item:guid:root"], ["i"], ["i", "https://example.com"],
  ])
  assert.deepEqual(all.map(x => x.id), [episodeId("e1"), showId("s1")])
  assert.deepEqual(all.map(x => x.hint), ["https://fountain.fm/episode/E", null])
})
