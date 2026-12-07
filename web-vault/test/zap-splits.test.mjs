// Split zaps on songs (NIP-57 Appendix G zap tags; Android ZapSplitsTest #3224): reading the tags, splitting an amount
// in whole sats that always add up, the tags a published song writes, and the publish form's rows. No zap is sent.
import test from "node:test"
import assert from "node:assert/strict"
import { npubEncode } from "nostr-tools/nip19"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { parseZapSplits, percentLabel, splitShares, splitsFromDraft, zapSplitTags } from "../src/readers/zap-splits.js"
import { parseSong, songItem } from "../src/readers/nostr-music.js"
import { songEvent } from "../src/net/audio-publish.js"

const [a, b, c] = [1, 2, 3].map(() => getPublicKey(generateSecretKey()))

test("weights are summed per pubkey; no weights = equal; partial weights = the unweighted get nothing", () => {
  assert.deepEqual(parseZapSplits([["zap", a, "wss://r.example.org", "1"], ["zap", b, "", "3"], ["zap", a, "wss://x.example.org", "1"]]),
    [{ pubkey: a, relay: "wss://r.example.org", weight: 2 }, { pubkey: b, relay: null, weight: 3 }])
  assert.deepEqual(parseZapSplits([["zap", a], ["zap", b]]).map(s => s.weight), [1, 1])
  assert.deepEqual(parseZapSplits([["zap", a, "", "2"], ["zap", b]]).map(s => s.pubkey), [a])
  assert.deepEqual(parseZapSplits([["zap", "nothex"], ["p", a]]), [])
  assert.deepEqual(parseZapSplits([["zap", a.toUpperCase(), "", "1"]]).map(s => s.pubkey), [a], "hex is lower-cased")
})

test("shares are whole sats that add up, the leftover going to the biggest remainders, ties to the earlier tag", () => {
  const three = parseZapSplits([["zap", a], ["zap", b], ["zap", c]])
  const s = splitShares(three, 100)
  assert.deepEqual(s.map(x => x.sats), [34, 33, 33])
  assert.equal(s.reduce((n, x) => n + x.sats, 0), 100)
  assert.deepEqual(splitShares(parseZapSplits([["zap", a, "", "60"], ["zap", b, "", "40"]]), 21).map(x => x.sats), [13, 8])
  assert.deepEqual(splitShares(three, 1).map(x => x.sats), [1, 0, 0], "a part under 1 sat is 0 (skipped when paying)")
  assert.deepEqual(splitShares([], 100), [])
  assert.equal(percentLabel(100 / 3), "33.3%")
  assert.equal(percentLabel(60), "60%")
})

test("a song carries its splits to the player, and a published song writes them as zap tags", () => {
  const ev = { id: "1", kind: 36787, pubkey: a, created_at: 1, content: "", tags: [["d", "x"], ["title", "T"], ["url", "https://cdn.example.org/a.mp3"], ["zap", b, "wss://relay.primal.net", "1"], ["zap", c, "wss://relay.primal.net", "1"]] }
  const song = parseSong(ev)
  assert.deepEqual(song.splits.map(s => s.pubkey), [b, c])
  assert.deepEqual(songItem(song).splits, song.splits)
  assert.deepEqual(parseSong({ ...ev, tags: ev.tags.filter(t => t[0] !== "zap") }).splits, [], "no zap tags: the author alone")
  const built = songEvent({ d: "x", title: "T", audio: { urls: ["https://cdn.example.org/a.mp3"], duration: 0 }, splits: [{ pubkey: b, relay: null, weight: 2 }, { pubkey: c, relay: "wss://relay.btcforplebs.com", weight: 0.5 }] })
  assert.deepEqual(built.tags.filter(t => t[0] === "zap"), [["zap", b, "wss://relay.primal.net", "2"], ["zap", c, "wss://relay.btcforplebs.com", "0.5"]])
  assert.deepEqual(zapSplitTags([{ pubkey: b, relay: null, weight: 0 }], "wss://r"), [], "weight 0 is left out")
})

test("the publish form's rows: npub or hex, weights above 0, a key twice adds up, blank rows ignored", () => {
  assert.deepEqual(splitsFromDraft([{ who: `nostr:${npubEncode(a)}`, weight: "2" }, { who: b, weight: "1" }, { who: "", weight: "1" }, { who: npubEncode(a), weight: "1" }]),
    { splits: [{ pubkey: a, relay: null, weight: 3 }, { pubkey: b, relay: null, weight: 1 }], error: null })
  assert.match(splitsFromDraft([{ who: "bob", weight: "1" }]).error, /isn't an npub/)
  assert.match(splitsFromDraft([{ who: b, weight: "0" }]).error, /above 0/)
})
