// Audio plan B5 (web): podcast discovery from Nostr (follows + Hop 2, WoT gate, boost-bot filter). Twin of Android
// PodcastDiscoveryTest.kt / iPhone PodcastDiscoveryTests.swift, plus the relay plan and a mute.
import { test } from "node:test"
import assert from "node:assert/strict"
import { gateWeb } from "../src/net/web-gate.js"
import { discoveryResult, ingest, newIndex } from "../src/readers/podcasts/podcast-discovery-index.js"
import { discoverPodcasts, firstRound, PODCAST_TAG_KINDS } from "../src/readers/podcasts/podcast-discovery.js"
import { feedUrl, isBotClient, isFakeGuid } from "../src/readers/podcasts/podcast-spam.js"
import { episodeId, showId } from "../src/readers/podcasts/podcast-id.js"

const key = c => c.repeat(64)
const me = key("0"), follow = key("1"), hop2 = key("2"), stranger = key("3"), showKey = key("4"), blockedKey = key("5")
const blockSet = (keys, extra = {}) => Object.assign(new Set(keys), { words: [], hashtags: new Set(), threads: new Set(), ...extra })
const gate = gateWeb({ own: [me], web: [follow], loose: [hop2], blocked: blockSet([blockedKey]) })

let serial = 0
const ev = (kind, by, { at = 1000, tags = [], content = "", id } = {}) => ({ id: id ?? `ev${++serial}`, pubkey: by, created_at: at, kind, tags, content })
const fountainNote = (by, episode, { show = "show-guid", client = "Fountain", at = 1000 } = {}) => ev(1, by, { at, content: "Listening to this", tags: [
  ["i", `podcast:item:guid:${episode}`, `https://fountain.fm/episode/${episode}`], ["k", "podcast:item:guid"],
  ["i", `podcast:guid:${show}`, "https://fountain.fm/show/x"], ["k", "podcast:guid"], ["client", client],
] })
const result = (events, g = gate) => discoveryResult(ingest(newIndex(), events), g)

test("only your web and Hop 2 count, web first; a blocked person adds nothing", () => {
  const r = result([fountainNote(stranger, "s"), fountainNote(hop2, "h"), fountainNote(follow, "f"), fountainNote(blockedKey, "f")])
  assert.deepEqual(r.mentions.map(m => m.podcastId), [episodeId("f"), episodeId("h")])
  assert.equal(r.mentions[0].people.ring, "web")
  assert.deepEqual(r.mentions[0].people.pubkeys, [follow])
  assert.equal(r.mentions[1].people.ring, "circle")
  assert.deepEqual(r.mentions[0].showId, showId("show-guid"))
  assert.equal(r.mentions[0].hint, "https://fountain.fm/episode/f")
})

test("a web change re-judges without a refetch, and a block takes it away again", () => {
  const index = ingest(newIndex(), [fountainNote(stranger, "s")])
  assert.equal(discoveryResult(index, gate).mentions.length, 0)
  const wider = gateWeb({ own: [me], web: [follow, stranger] })
  assert.deepEqual(discoveryResult(index, wider).mentions.map(m => m.podcastId), [episodeId("s")])
  assert.equal(discoveryResult(index, gateWeb({ own: [me], web: [follow, stranger], blocked: blockSet([stranger]) })).mentions.length, 0)
})

test("a muted word hides a note", () => {
  const muted = gateWeb({ own: [me], web: [follow], blocked: blockSet([], { words: ["listening"] }) })
  assert.equal(result([fountainNote(follow, "f")], muted).mentions.length, 0)
})

test("circle-only rows are rationed: one per author", () => {
  assert.equal(result(Array.from({ length: 30 }, (_, n) => fountainNote(hop2, `h${n}`))).mentions.length, 1)
})

test("more mentioners rank higher", () => {
  const other = key("6")
  const r = result([fountainNote(follow, "one", { at: 2000 }), fountainNote(follow, "two"), fountainNote(other, "two")], gateWeb({ own: [me], web: [follow, other] }))
  assert.deepEqual(r.mentions.map(m => m.podcastId), [episodeId("two"), episodeId("one")])
  assert.equal(r.mentions[0].people.pubkeys.length, 2)
  assert.equal(r.mentions[0].noteIds.length, 2)
})

test("boost bots, fake GUIDs and junk-only r tags are dropped", () => {
  const r = result([
    fountainNote(follow, "a", { client: "BoostMeBuddy" }), fountainNote(follow, "b", { client: "Boostr_Bot" }),
    fountainNote(follow, "c", { client: "bullishBoosts" }), fountainNote(follow, "d", { client: "SomeNewBoostThing" }),
    fountainNote(follow, "e", { client: "localbitcoiners" }), fountainNote(follow, "ffffffff-ffff-ffff-ffff-ffffffffffff"),
    ev(1, follow, { tags: [["i", "podcast:item:guid:g"], ["r", "https://example.com/x"]] }), fountainNote(follow, "real"),
  ])
  assert.deepEqual(r.mentions.map(m => m.podcastId), [episodeId("real")])
})

test("a show-only note mentions the show", () => {
  const m = result([ev(1, follow, { tags: [["i", "podcast:guid:abc"], ["k", "podcast:guid"]] })]).mentions
  assert.deepEqual(m.map(x => x.podcastId), [showId("abc")])
  assert.equal(m[0].showId, null)
})

test("10054 gives feeds and shows; the newest list wins; a chosen url counts even when it doesn't look like a feed", () => {
  const r = result([
    ev(10054, follow, { at: 1, tags: [["url", "https://old.example/rss"]] }),
    ev(10054, follow, { at: 2, tags: [["d", "favorite-podcasts"], ["url", "https://feeds.libsyn.com/587535/rss"], ["url", "https://some.host/show-page-not-feed-looking"],
      ["url", "javascript:alert(1)"], ["p", showKey], ["p", blockedKey], ["p", "not-a-key"]] }),
  ])
  assert.deepEqual(new Set(r.feeds.map(f => f.url)), new Set(["https://feeds.libsyn.com/587535/rss", "https://some.host/show-page-not-feed-looking"]))
  assert.deepEqual([...r.feeds[0].sources], ["favorites"])
  assert.deepEqual(r.shows.map(s => s.pubkey), [showKey])
})

test("a listed NIP-F4 show gets its metadata and episodes even when its key is outside", () => {
  const r = result([
    ev(10054, follow, { tags: [["p", showKey]] }),
    ev(10154, showKey, { tags: [["title", "Buidlberg"], ["description", "Crypto."], ["image", "https://img/a.png"], ["website", "https://w"], ["p", key("9"), "host"]] }),
    ev(54, showKey, { at: 5, tags: [["title", "#33"], ["audio", "https://aether.example/33.mp3", "audio/mpeg", "3735353"], ["duration", "311"],
      ["published_at", "1795892964"], ["i", "podcast:item:guid:https://aether.example/ep/33"], ["r", "https://aether.example/buidlberg/33-page/"]] }),
    ev(54, showKey, { tags: [["title", "no audio"]] }),
  ])
  assert.equal(r.shows.length, 1)
  const s = r.shows[0]
  assert.equal(s.title, "Buidlberg")
  assert.deepEqual(s.hosts, [], "no 10064/10164 from the host: not verified")
  assert.deepEqual(s.claimedHosts, [key("9")])
  assert.equal(s.episodes.length, 1)
  const e = s.episodes[0]
  assert.equal(e.audioUrl, "https://aether.example/33.mp3")
  assert.equal(e.mimeType, "audio/mpeg")
  assert.equal(e.byteSize, 3_735_353)
  assert.equal(e.duration, 311)
  assert.equal(e.published, 1_795_892_964)
  assert.deepEqual(e.podcastIds, [episodeId("https://aether.example/ep/33")])
  assert.equal(r.feeds.length, 0, "an episode web page is not a feed")
})

test("a stranger's NIP-F4 show with no listing is hidden; one a follow hosts is shown once the follow's own list names it", () => {
  const index = ingest(newIndex(), [ev(10154, showKey, { tags: [["title", "X"]] }), ev(54, showKey, { tags: [["audio", "https://a/1.mp3"]] })])
  assert.equal(discoveryResult(index, gate).shows.length, 0)
  ingest(index, [ev(10154, showKey, { at: 2000, tags: [["title", "X"], ["p", follow, "host"]] }), ev(10064, follow, { tags: [["p", showKey]] })])
  assert.deepEqual(discoveryResult(index, gate).shows.map(s => s.title), ["X"])
  assert.deepEqual(discoveryResult(index, gate).shows[0].hosts, [follow])
})

test("fake host claim: a stranger's show naming your follow as host stays hidden, and the follow reads as 'claims host'", () => {
  const fake = [ev(10154, showKey, { tags: [["title", "Borrowed name"], ["p", follow, "host"]] }), ev(54, showKey, { tags: [["audio", "https://a/1.mp3"]] })]
  assert.equal(result(fake).shows.length, 0, "a host the show names but whose lists don't list it adds no ring")
  // The follow lists some other show: still a claim.
  assert.equal(result([...fake, ev(10164, follow, { tags: [["p", key("7")]] })]).shows.length, 0)
  // Listed by someone, so the row is in, but the host stays a claim.
  const listed = result([...fake, ev(10054, hop2, { tags: [["p", showKey]] })]).shows[0]
  assert.deepEqual(listed.hosts, [])
  assert.deepEqual(listed.claimedHosts, [follow])
  assert.equal(listed.people.ring, "circle", "only the hop-2 lister counts, not the claimed follow")
})

test("host lists: either 10064 or 10164 verifies, and the newest across both wins", () => {
  const meta = ev(10154, showKey, { tags: [["title", "X"], ["p", follow, "host"]] })
  const ep = ev(54, showKey, { tags: [["audio", "https://a/1.mp3"]] })
  const shown = evs => result([meta, ep, ...evs]).shows.map(s => s.hosts)
  assert.deepEqual(shown([ev(10164, follow, { tags: [["p", showKey]] })]), [[follow]])
  // Dropped from the newer 10164: no longer a host.
  assert.deepEqual(shown([ev(10064, follow, { at: 5, tags: [["p", showKey]] }), ev(10164, follow, { at: 6, tags: [] })]), [])
  // Added back in a newer 10064.
  assert.deepEqual(shown([ev(10164, follow, { at: 6, tags: [] }), ev(10064, follow, { at: 7, tags: [["p", showKey]] })]), [[follow]])
})

test("readers keep the newest 54 per item guid; a 54 with no guid stands alone", () => {
  const g = guid => ["i", `podcast:item:guid:${guid}`]
  const eps = result([
    ev(10054, follow, { tags: [["p", showKey]] }),
    ev(54, showKey, { at: 1, tags: [["title", "Ep 1"], ["audio", "https://a/1.mp3"], g("one")] }),
    ev(54, showKey, { at: 3, tags: [["title", "Ep 1 (fixed)"], ["audio", "https://a/1b.mp3"], g("one")] }),
    ev(54, showKey, { at: 2, tags: [["title", "Ep 2"], ["audio", "https://a/2.mp3"], g("two")] }),
    ev(54, showKey, { at: 4, tags: [["title", "No guid A"], ["audio", "https://a/x.mp3"]] }),
    ev(54, showKey, { at: 5, tags: [["title", "No guid B"], ["audio", "https://a/y.mp3"]] }),
  ]).shows[0].episodes.map(e => e.title)
  assert.deepEqual(new Set(eps), new Set(["Ep 1 (fixed)", "Ep 2", "No guid A", "No guid B"]))
})

test("discoverPodcasts asks named hosts for their 10064 and 10164 from their write relays", async () => {
  const asked = []
  const query = (relays, filter) => {
    asked.push({ relays, filter })
    if (filter.kinds.includes(10054) && filter.authors?.includes(follow)) return [ev(10054, follow, { tags: [["p", showKey]] }), ev(10154, showKey, { tags: [["title", "X"], ["p", hop2, "host"]] })]
    if (filter.kinds.includes(10064) && filter.authors?.includes(hop2)) return [ev(10164, hop2, { tags: [["p", showKey]] })]
    return []
  }
  const fetchLists = ({ follows }) => new Map(follows.includes(hop2) ? [[hop2, ["wss://host-writes"]]] : [])
  const index = await discoverPodcasts({ follows: [follow], readRelays: ["wss://read"], gate, query, fetchLists })
  const last = asked[asked.length - 1]
  assert.deepEqual(last.filter.kinds, [10064, 10164])
  assert.deepEqual(last.filter.authors, [hop2])
  assert.deepEqual(last.relays, ["wss://read", "wss://host-writes"])
  assert.deepEqual(discoveryResult(index, gate).shows[0].hosts, [hop2])
})

test("podstr needs audio and keeps the newest per address", () => {
  const shows = result([
    ev(30054, follow, { tags: [["d", "assess:1"], ["r", "https://www.youtube.com/watch?v=x"]] }),
    ev(30054, follow, { at: 1, tags: [["d", "ep1"], ["title", "Old"], ["audio", "https://nostr.download/a.m4a", "audio/mp4"]] }),
    ev(30054, follow, { at: 2, tags: [["d", "ep1"], ["title", "Test"], ["audio", "https://nostr.download/a.m4a", "audio/mp4"], ["pubdate", "Sun, 18 Oct 2026 15:35:43 GMT"], ["duration", "8"]] }),
  ]).shows
  assert.equal(shows.length, 1)
  assert.deepEqual(shows[0].episodes.map(e => e.title), ["Test"])
  assert.equal(shows[0].episodes[0].dTag, "ep1")
  assert.equal(shows[0].episodes[0].duration, 8)
  assert.equal(shows[0].episodes[0].published, 1_792_337_743)
})

test("feed links from r tags and text", () => {
  const r = result([ev(1, follow, { tags: [["r", "https://serve.podhome.fm/rss/43a4"], ["r", "https://example.com/rss"]],
    content: "New show! https://anchor.fm/s/abc/podcast/rss, and https://feeds.example.org/show.xml#top also https://cdn.example/ep.mp3" })])
  assert.deepEqual(new Set(r.feeds.map(f => f.url)), new Set(["https://serve.podhome.fm/rss/43a4", "https://anchor.fm/s/abc/podcast/rss", "https://feeds.example.org/show.xml"]))
})

test("the feed-link guess", () => {
  assert.ok(feedUrl("https://feeds.megaphone.fm/PHTE1735028597"))
  assert.ok(feedUrl("https://www.spreaker.com/show/5828320/episodes/feed"))
  assert.ok(feedUrl("https://sasquatchchronicles.libsyn.com/rss"))
  assert.equal(feedUrl("https://fountain.fm/episode/EaHB9ck33Gty4DwIfzNX"), null)
  assert.equal(feedUrl("https://feeds.fountain.fm/x/ORIGINAL.mp3"), null)
  assert.equal(feedUrl("ftp://feeds.example/rss"), null)
})

test("real live shapes", () => {
  assert.ok(isBotClient("BoostMeBitch"))
  assert.equal(isBotClient("Fountain"), false)
  assert.equal(isFakeGuid("917393e3-1b1e-5cef-ace4-edaa54e1f810"), false)
  assert.ok(isFakeGuid("gggggggg-gggg"))
  assert.equal(isFakeGuid("f"), false, "short GUIDs are not judged")
})

test("the relay plan: follows on your read relays and their outbox picks, Hop 2 unfiltered on your read relays only", () => {
  const jobs = firstRound([follow, hop2], ["wss://read"], new Map([["wss://out", [hop2]]]), 100 * 86400)
  assert.deepEqual(jobs.map(j => [j.relays, j.filter.authors ?? j.filter["#P"] ?? "any", j.filter.kinds]), [
    [["wss://read"], [follow, hop2], [10054, 10154, 54, 30054]], [["wss://read"], [follow, hop2], [1]], [["wss://read"], [follow, hop2], [9735]],
    [["wss://out"], [hop2], [10054, 10154, 54, 30054]], [["wss://out"], [hop2], [1]], [["wss://out"], [hop2], [9735]],
    [["wss://read"], "any", [10054, 10154, 54, 30054]], [["wss://read"], "any", [1]],
  ])
  assert.deepEqual(jobs[1].filter["#k"], PODCAST_TAG_KINDS)
  // Boost receipts: the follow is the uppercase P (booster), never the author (the lightning service signs), last 30 days.
  assert.deepEqual(jobs[2].filter, { kinds: [9735], "#P": [follow, hop2], "#k": PODCAST_TAG_KINDS, since: 70 * 86400, limit: 500 })
})

test("discoverPodcasts asks, then fetches listed shows' own episodes from their write relays", async () => {
  const asked = []
  const query = (relays, filter) => {
    asked.push({ relays, filter })
    if (filter.kinds.includes(10054) && filter.authors?.includes(follow)) return [ev(10054, follow, { tags: [["p", showKey]] })]
    if (filter.kinds.includes(54) && filter.authors?.includes(showKey)) return [ev(54, showKey, { tags: [["title", "Ep"], ["audio", "https://b/1.mp3"]] })]
    return []
  }
  const fetchLists = ({ follows }) => new Map(follows.includes(showKey) ? [[showKey, ["wss://show-writes"]]] : [])
  const index = await discoverPodcasts({ follows: [follow], readRelays: ["wss://read"], gate, query, fetchLists })
  const last = asked[asked.length - 1]
  assert.deepEqual(last.relays, ["wss://read", "wss://show-writes"])
  assert.deepEqual(last.filter.authors, [showKey])
  assert.deepEqual(discoveryResult(index, gate).shows[0].episodes.map(e => e.title), ["Ep"])
})
