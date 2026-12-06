// "Boosted by people you follow" (NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md): receipt checks, the note <-> receipt
// join, ordering, the tile line and the local resolver. Receipts are built the way Fountain's are (verified 2026-12-06
// against relay.primal.net): a 9735 whose `description` is the booster's signed 9734 with the same `i`/`k` tags.
import { test } from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { neventEncode } from "nostr-tools/nip19"
import { gateWeb } from "../src/net/web-gate.js"
import { boostedLine, boostedRows, boostReceipt, clean, referencedIds } from "../src/readers/podcasts/podcast-boosts.js"
import { boostTile, feedsByGuid, nostrEpisodesByGuid } from "../src/readers/podcasts/podcast-boost-tiles.js"
import { boostedFrom } from "../src/readers/podcasts/usePodcastDiscovery.js"
import { ingest, newIndex } from "../src/readers/podcasts/podcast-discovery-index.js"
import { episodeId, feedGuid, showId } from "../src/readers/podcasts/podcast-id.js"

const NOW = 1_796_560_000
const fountain = "b866ce76be5b826695980248322b8df4c381608ffa5a5b47c4f3abe0d8f767a5"
const person = () => { const sk = generateSecretKey(); return { sk, pk: getPublicKey(sk) } }
const henrik = person(), ana = person(), bo = person(), stranger = person(), me = person()
const blockSet = (keys = []) => Object.assign(new Set(keys), { words: [], hashtags: new Set(), threads: new Set() })
const gate = gateWeb({ own: [me.pk], web: [henrik.pk, ana.pk, bo.pk], blocked: blockSet() })
const follows = [henrik.pk, ana.pk, bo.pk]

const podTags = (ep, show = "show-1") => [
  ["k", "podcast:item:guid"], ["i", `podcast:item:guid:${ep}`, `https://fountain.fm/episode/${ep}`],
  ["k", "podcast:guid"], ["i", `podcast:guid:${show}`, `https://fountain.fm/show/${show}`],
]
let serial = 0
const hexId = () => (++serial).toString(16).padStart(64, "0")

/** A Fountain-style receipt. `requestTags`/`P`/`at` let a test forge one part. */
function receipt(who, ep, { msats = 200_000, show, at = NOW - 3600, P = who.pk, requestTags, receiptTags, content = "" } = {}) {
  const req = finalizeEvent({ kind: 9734, created_at: at, content, tags: [["relays", "wss://r"], ["amount", String(msats)], ["p", fountain], ...(requestTags ?? podTags(ep, show))] }, who.sk)
  return { id: hexId(), pubkey: fountain, kind: 9735, created_at: at + 2, content: "", sig: "x",
    tags: [["p", fountain], ["P", P], ["description", JSON.stringify(req)], ...(receiptTags ?? podTags(ep, show))] }
}
const note = (who, ep, { content = "Great episode https://fountain.fm/episode/x", at = NOW - 3500, show, client = "Fountain" } = {}) =>
  ({ id: hexId(), pubkey: who.pk, kind: 1, created_at: at, content, sig: "x", tags: [...podTags(ep, show), ["client", client]] })

test("a receipt counts only when the booster's own signed request backs it", () => {
  const good = boostReceipt(receipt(henrik, "e1"))
  assert.equal(good.booster, henrik.pk)
  assert.equal(good.sats, 200)
  assert.deepEqual(good.ids.map(x => x.id), [episodeId("e1"), showId("show-1")])

  assert.equal(boostReceipt(receipt(henrik, "e1", { P: ana.pk })), null, "P names someone other than the request's signer")
  const tampered = receipt(henrik, "e1")
  const d = JSON.parse(tampered.tags[2][1]); d.tags[1] = ["amount", "999000"]; tampered.tags[2][1] = JSON.stringify(d)
  assert.equal(boostReceipt(tampered), null, "a request edited after signing fails its signature")
  assert.equal(boostReceipt(receipt(henrik, "e1", { receiptTags: podTags("other-episode") })), null, "receipt names an item the request didn't")
  assert.equal(boostReceipt({ ...receipt(henrik, "e1"), tags: [["P", henrik.pk], ...podTags("e1")] }), null, "no description")
  assert.equal(boostReceipt(receipt(henrik, "e1", { receiptTags: [["p", fountain]] })), null, "no podcast IDs")
})

test("item GUIDs that are URLs stay opaque strings", () => {
  const url = "https://bowlafterbowl.com/episodes/episode-470/"
  const rows = boostedRows({ receipts: [receipt(henrik, url)], follows, gate, now: NOW })
  assert.deepEqual(rows[0].podcastId, episodeId(url))
})

test("only follows count; blocked follows, strangers and old boosts don't", () => {
  const blocked = gateWeb({ own: [me.pk], web: follows, blocked: blockSet([bo.pk]) })
  const rows = boostedRows({
    receipts: [receipt(henrik, "a"), receipt(stranger, "b"), receipt(bo, "c"), receipt(ana, "d", { at: NOW - 31 * 86400 })],
    notes: [note(stranger, "e"), note(bo, "f")], follows, gate: blocked, now: NOW,
  })
  assert.deepEqual(rows.map(r => r.podcastId.guid), ["a"])
})

test("a note pointing at its receipt adds the message, not a second boost; a note alone counts with no sats", () => {
  const r = receipt(henrik, "e1", { msats: 1_000_000 })
  const linked = note(henrik, "e1", { content: `Some good takes https://fountain.fm/episode/x nostr:${neventEncode({ id: r.id })}` })
  const alone = note(ana, "e1", { content: "Loved it" })
  const rows = boostedRows({ receipts: [r], notes: [linked, alone], follows, gate, now: NOW })
  assert.equal(rows.length, 1)
  assert.equal(rows[0].sats, 1000)
  assert.deepEqual(new Set(rows[0].boosters), new Set([henrik.pk, ana.pk]))
  assert.deepEqual(rows[0].messages.map(m => m.text).sort(), ["Loved it", "Some good takes"])
  assert.deepEqual(rows[0].showId, showId("show-1"))

  // The join, seen on its own: a linked note naming only the show still lands on the receipt's episode, not a show row.
  const showOnly = { ...note(henrik, "x", { content: `Hi nostr:${neventEncode({ id: r.id })}` }), tags: [["k", "podcast:guid"], ["i", "podcast:guid:show-1"]] }
  const joined = boostedRows({ receipts: [r], notes: [showOnly], follows, gate, now: NOW })
  assert.deepEqual(joined.map(x => x.podcastId), [episodeId("e1")])
  assert.deepEqual(joined[0].messages, [{ pubkey: henrik.pk, text: "Hi" }])
})

test("order: most boosters, then most sats, then newest; the same person twice is one booster", () => {
  const rows = boostedRows({
    receipts: [
      receipt(henrik, "two-people"), receipt(ana, "two-people"),
      receipt(bo, "rich", { msats: 50_000_000 }), receipt(bo, "rich", { msats: 50_000_000, at: NOW - 100 }),
      receipt(henrik, "newer", { at: NOW - 10 }), receipt(henrik, "older", { at: NOW - 9000 }),
    ], follows, gate, now: NOW,
  })
  assert.deepEqual(rows.map(r => r.podcastId.guid), ["two-people", "rich", "newer", "older"])
  assert.deepEqual(rows[1].boosters, [bo.pk])
  assert.equal(rows[1].sats, 100_000)
})

test("a show-only boost is a show row", () => {
  const show = [["k", "podcast:guid"], ["i", "podcast:guid:s9", "https://fountain.fm/show/s9"]]
  const rows = boostedRows({ receipts: [receipt(henrik, "", { requestTags: show, receiptTags: show })], follows, gate, now: NOW })
  assert.deepEqual(rows[0].podcastId, showId("s9"))
  assert.equal(rows[0].showId, null)
})

test("the tile line names the newest booster and counts the rest", () => {
  const nameOf = pk => (pk === henrik.pk ? "Henrik" : "")
  assert.equal(boostedLine([henrik.pk], nameOf), "Boosted by Henrik")
  assert.equal(boostedLine([henrik.pk, ana.pk, bo.pk], nameOf), "Boosted by Henrik + 2")
  assert.equal(boostedLine([ana.pk], nameOf), "Boosted by someone")
  assert.equal(boostedLine([], nameOf), "")
})

test("messages lose links and nostr references; nevent and note references are read", () => {
  assert.equal(clean("Hi  https://fountain.fm/x\nnostr:nevent1abc there"), "Hi there")
  const id = "a".repeat(64)
  assert.deepEqual(referencedIds(`x nostr:${neventEncode({ id })} y`), [id])
})

test("discovery keeps receipts from the relays and the page builds the row from them", () => {
  const index = ingest(newIndex(), [receipt(henrik, "e1"), note(ana, "e2"), note(ana, "e3", { client: "BoostMeBuddy" })])
  const rows = boostedFrom(index, follows, gate, NOW)
  assert.deepEqual(rows.map(r => r.podcastId.guid).sort(), ["e1", "e2"], "a bot-client note stays out")
})

test("tiles resolve from a Nostr episode, a known feed, or stay text with the boost's link", () => {
  const [row] = boostedRows({ receipts: [receipt(henrik, "item-1", { show: feedGuid("https://feeds.example.org/show.xml") })], follows, gate, now: NOW })
  // Nothing known: a text tile that opens the boost's own link only.
  const text = boostTile(row, {})
  assert.equal(text.ref, null)
  assert.equal(text.link, "https://fountain.fm/episode/item-1")
  assert.equal(text.title, "Episode on fountain.fm")

  // A feed the page knows by URL: a show tile to load, then the episode once loaded.
  const feeds = feedsByGuid(["https://feeds.example.org/show.xml"])
  const loading = boostTile(row, { feeds })
  assert.deepEqual(loading.ref, { type: "feed", url: "https://feeds.example.org/show.xml" })
  assert.equal(loading.episode, null)
  const feed = { title: "Show", imageUrl: "https://a/i.jpg", guid: "declared", episodes: [{ title: "Ep 1", guid: "item-1", enclosureUrl: "https://a/1.mp3" }] }
  const loaded = boostTile(row, { feeds, stateOf: () => ({ state: "loaded", feed }) })
  assert.equal(loaded.title, "Ep 1")
  assert.equal(loaded.episode.audioUrl, "https://a/1.mp3")
  assert.equal(feedsByGuid(["https://feeds.example.org/show.xml"], () => ({ feed })).get("declared"), "https://feeds.example.org/show.xml")
  assert.equal(boostTile(row, { feeds, stateOf: () => ({ state: "failed" }) }).ref, null, "a feed that can't load falls back to text")

  // A Nostr episode with the same item GUID.
  const show = { pubkey: "c".repeat(64), title: "N", imageUrl: null, episodes: [{ eventId: "e", title: "Nostr ep", audioUrl: "https://b/1.mp3", podcastIds: [episodeId("item-1")] }] }
  const nostr = boostTile(row, { nostrEpisodes: nostrEpisodesByGuid([show]) })
  assert.equal(nostr.title, "Nostr ep")
  assert.deepEqual(nostr.ref, { type: "nostr", pubkey: show.pubkey })
})
