// gruuv fit item 5 (RESEARCH NV_GRUUV_FIT_2026_12_05): "Listening now" from follows' kind 30315 music statuses.
import { test } from "node:test"
import assert from "node:assert/strict"
import { followsNowPlaying, latestNowPlaying, parseNowPlaying, visibleNowPlaying } from "../src/readers/nostr-now-playing.js"
import { muteSet } from "../src/net/blocks.js"

const NOW = 1_796_554_800
// Shapes from live statuses on relay.primal.net (12-06): Amethyst with an expiration, gruuv's alt.
const st = (content, { at = NOW - 60, exp = NOW + 500, pubkey = "a", id = `${pubkey}${at}`, d = "music", extra = [] } = {}) => ({
  kind: 30315, id, pubkey, created_at: at, content,
  tags: [["d", d], ...(exp ? [["expiration", String(exp)]] : []), ...extra],
})

test("a music status still playing; ended, expired, cleared and general ones are not", () => {
  const p = parseNowPlaying(st("Negoro Angin (Remix) - Risky Fvnky V2", { extra: [["r", "https://wavlake.com/track/x"], ["client", "Amethyst"]] }), NOW)
  assert.equal(p.text, "Negoro Angin (Remix) - Risky Fvnky V2")
  assert.equal(p.link, "https://wavlake.com/track/x")
  assert.equal(parseNowPlaying(st("Old", { exp: NOW - 1 }), NOW), null, "expired")
  assert.equal(parseNowPlaying(st("", {}), NOW), null, "cleared")
  assert.equal(parseNowPlaying(st("Working", { d: "general" }), NOW), null)
  assert.ok(parseNowPlaying(st("No expiry, recent", { exp: null, at: NOW - 3600 }), NOW))
  assert.equal(parseNowPlaying(st("No expiry, stale", { exp: null, at: NOW - 3 * 3600 }), NOW), null)
})

test("one per person, the newest: a newer cleared status hides an older song", () => {
  const list = latestNowPlaying([
    st("Song A", { pubkey: "a", at: NOW - 300 }), st("", { pubkey: "a", at: NOW - 100 }),
    st("Song B1", { pubkey: "b", at: NOW - 400 }), st("Song B2", { pubkey: "b", at: NOW - 50 }),
  ], NOW)
  assert.deepEqual(list.map(p => [p.pubkey, p.text]), [["b", "Song B2"]])
})

test("follows' statuses are asked by author with d music, since six hours back; blocks and mutes apply", async () => {
  const asked = []
  const query = async (urls, f) => { asked.push(f); return [st("Mine", { pubkey: "a" }), st("Stranger", { pubkey: "z" })] }
  const list = await followsNowPlaying({ follows: ["a"], readRelays: ["wss://relay.primal.net"], now: NOW, query, fetchLists: async () => new Map() })
  assert.deepEqual(asked.map(f => [f.kinds, f.authors, f["#d"], f.since]), [[[30315], ["a"], ["music"], NOW - 6 * 3600]])
  assert.deepEqual(list.map(p => p.text), ["Mine"])
  assert.deepEqual(visibleNowPlaying(list, new Set(["a"])), [])
  const muted = muteSet([], [["word", "mine"]])
  assert.equal(visibleNowPlaying(list, muted).length, 0)
})
