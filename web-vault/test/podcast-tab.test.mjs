// Audio plan B6 (web): episode refs (guid-less episodes too), show notes as text, the feed loader's no-proxy rule.
import { test } from "node:test"
import assert from "node:assert/strict"
import { npubEncode } from "nostr-tools/nip19"
import { durationLabel, episodeFromFeed, episodeFromNostr, episodeItem, feedPodcaster, peopleLine, plainText } from "../src/readers/podcasts/podcast-episode-ref.js"
import { fetchFeed, fetchableUrl, forgetShows, LOAD_ERRORS, loadShow, nostrShowFrom, showState } from "../src/readers/podcasts/podcast-feed-loader.js"
import { allowsSpeed, skipsBySeconds } from "../src/readers/audio-playback.js"

const feed = { title: "Show", imageUrl: "https://img/show.jpg" }
const ep = (extra = {}) => ({ title: "Ep", guid: "g1", enclosureUrl: "https://m/1.mp3", isBlocked: false, summary: "<p>Hi &amp; <b>bye</b></p>", ...extra })

test("an RSS episode: guid is the play key and the comment target", () => {
  const r = episodeFromFeed(ep(), feed, "https://f/rss")
  assert.equal(r.playKey, "g1")
  assert.deepEqual(r.podcastId, { type: "episode", guid: "g1" })
  assert.equal(r.artUrl, "https://img/show.jpg", "the show's art stands in")
  assert.equal(r.summary, "Hi & bye")
  const item = episodeItem(r)
  assert.equal(item.id, "podcast:g1")
  assert.deepEqual(item.source, { kind: "episode", id: "g1" })
  assert.ok(skipsBySeconds(item) && allowsSpeed(item), "episodes skip by seconds and take speed")
})

test("a guid-less episode plays by its audio URL, but its player source points at no comment target", () => {
  const r = episodeFromFeed(ep({ guid: null }), feed, "https://f/rss")
  assert.equal(r.playKey, "https://m/1.mp3")
  assert.equal(r.podcastId, null)
  assert.deepEqual(episodeItem(r).source, { kind: "episode", id: null })
})

test("the podcaster to zap: the feed's npub as hex (linked by the feed), or a Nostr show's own key", () => {
  const hex = "7".repeat(64)
  assert.equal(feedPodcaster({ linkedNpub: npubEncode(hex) }), hex)
  assert.equal(feedPodcaster({ linkedNpub: null }), null)
  assert.equal(feedPodcaster({ linkedNpub: "npub1bad" }), null)
  const r = episodeFromFeed(ep(), { ...feed, linkedNpub: npubEncode(hex) }, "u")
  assert.equal(r.podcaster, hex)
  assert.equal(r.linkedByFeed, true)
  const show = { pubkey: "c".repeat(64), title: "N" }
  const n = episodeFromNostr({ eventId: "e", audioUrl: "https://b/1.mp3", title: "x", podcastIds: [] }, show)
  assert.equal(n.podcaster, show.pubkey)
  assert.equal(n.linkedByFeed, false)
})

test("blocked or non-http episodes give no ref", () => {
  assert.equal(episodeFromFeed(ep({ isBlocked: true }), feed, "u"), null)
  assert.equal(episodeFromFeed(ep({ enclosureUrl: "ftp://m/1.mp3" }), feed, "u"), null)
})

test("a Nostr episode: its NIP-73 guid when it has one, else its event id", () => {
  const show = { pubkey: "c".repeat(64), title: "N", imageUrl: null }
  const base = { eventId: "ev1", audioUrl: "https://blossom/abc.mp3", title: "", podcastIds: [], imageUrl: null }
  assert.equal(episodeFromNostr(base, show).playKey, "nostr:ev1")
  assert.equal(episodeFromNostr(base, show).title, "Untitled episode")
  assert.equal(episodeFromNostr({ ...base, podcastIds: [{ type: "show", guid: "s" }, { type: "episode", guid: "e" }] }, show).playKey, "e")
})

test("show notes as plain text: breaks kept, tags gone, escaped tags stay text", () => {
  assert.equal(plainText("a<br>b<p>c</p>d"), "a\nbc\nd", "a closing block ends a line, as on Android")
  assert.equal(plainText("&lt;script&gt;x&lt;/script&gt; &#x26; &#39;"), "<script>x</script> & '")
  assert.equal(plainText("x\n\n\n\n\ny"), "x\n\ny")
})

test("labels", () => {
  assert.equal(durationLabel(3840), "1 h 4 min")
  assert.equal(durationLabel(2280), "38 min")
  assert.equal(durationLabel(45), "45 s")
  assert.equal(durationLabel(null), "")
  const people = { pubkeys: ["a", "b", "c"] }
  assert.equal(peopleLine(people, "Listed", pk => (pk === "a" ? "Alice" : "")), "Listed by Alice and 2 others")
  assert.equal(peopleLine({ pubkeys: ["z"] }, "Shared"), "Shared by someone")
})

test("an http feed from an https page is asked over https; junk isn't asked", () => {
  assert.equal(fetchableUrl("http://f.example/rss", "https:"), "https://f.example/rss")
  assert.equal(fetchableUrl("http://f.example/rss", "http:"), "http://f.example/rss")
  assert.equal(fetchableUrl("javascript:1", "https:"), null)
})

const RSS = `<rss><channel><title>T</title><item><title>E</title><guid>g</guid><enclosure url="https://m/e.mp3"/></item></channel></rss>`
const res = (body, { status = 200, length } = {}) => ({ ok: status < 400, status, headers: { get: k => (k === "content-length" ? length ?? null : null) }, text: async () => body })

test("no proxy: a feed whose host refuses the browser says it can't load on the web; offline says offline", async () => {
  const refused = async () => { throw new TypeError("Failed to fetch") }
  assert.deepEqual(await fetchFeed("https://f/rss", { fetchImpl: refused, online: true }), { error: LOAD_ERRORS.web })
  assert.deepEqual(await fetchFeed("https://f/rss", { fetchImpl: refused, online: false }), { error: LOAD_ERRORS.offline })
  assert.match(LOAD_ERRORS.web, /can't load on the web/)
})

test("a feed that allows browsers loads; errors say why", async () => {
  const ok = await fetchFeed("https://f/rss", { fetchImpl: async () => res(RSS) })
  assert.equal(ok.feed.title, "T")
  assert.equal((await fetchFeed("https://f/rss", { fetchImpl: async () => res("", { status: 404 }) })).error, "The show's server answered 404.")
  assert.equal((await fetchFeed("https://f/rss", { fetchImpl: async () => res("<html/>") })).error, LOAD_ERRORS.notFeed)
  assert.equal((await fetchFeed("https://f/rss", { fetchImpl: async () => res(RSS, { length: String(64 << 20) }) })).error, LOAD_ERRORS.tooBig)
})

test("loadShow holds a feed, shares one fetch, and keeps a good copy over a failed refresh", async () => {
  forgetShows()
  let calls = 0
  const ref = { type: "feed", url: "https://f/rss" }
  const once = async () => { calls++; return res(RSS) }
  await Promise.all([loadShow(ref, { fetchImpl: once }), loadShow(ref, { fetchImpl: once })])
  assert.equal(calls, 1)
  assert.equal(showState(ref).state, "loaded")
  await loadShow(ref, { force: true, fetchImpl: async () => { throw new TypeError("x") } })
  assert.equal(showState(ref).feed.title, "T")
})

test("fake host claim on a show page: a named host whose own list doesn't name the show reads as a claim", () => {
  const pk = "d".repeat(64), real = "a".repeat(64), fake = "b".repeat(64)
  const s = nostrShowFrom(pk, [
    { id: "m", pubkey: pk, kind: 10154, created_at: 1, tags: [["title", "X"], ["p", real, "host"], ["p", fake, "host"]], content: "" },
    { id: "l1", pubkey: real, kind: 10164, created_at: 1, tags: [["p", pk]], content: "" },
    { id: "l2", pubkey: fake, kind: 10064, created_at: 1, tags: [["p", "c".repeat(64)]], content: "" },
    { id: "e1", pubkey: pk, kind: 54, created_at: 1, tags: [["title", "Old cut"], ["audio", "https://b/1.mp3"], ["i", "podcast:item:guid:u1"]], content: "" },
    { id: "e2", pubkey: pk, kind: 54, created_at: 2, tags: [["title", "New cut"], ["audio", "https://b/1.mp3"], ["i", "podcast:item:guid:u1"]], content: "" },
  ])
  assert.deepEqual(s.hosts, [real])
  assert.deepEqual(s.claimedHosts, [fake])
  assert.deepEqual(s.episodes.map(e => e.title), ["New cut"])
})

test("a Nostr show from its own events: newest metadata, podstr newest per d, someone else's events ignored", () => {
  const pk = "d".repeat(64)
  const s = nostrShowFrom(pk, [
    { id: "m1", pubkey: pk, kind: 10154, created_at: 1, tags: [["title", "Old"]], content: "" },
    { id: "m2", pubkey: pk, kind: 10154, created_at: 2, tags: [["title", "New"], ["image", "https://i/x.png"]], content: "" },
    { id: "p1", pubkey: pk, kind: 30054, created_at: 1, tags: [["d", "a"], ["title", "A1"], ["audio", "https://b/a.m4a"]], content: "" },
    { id: "p2", pubkey: pk, kind: 30054, created_at: 3, tags: [["d", "a"], ["title", "A2"], ["audio", "https://b/a.m4a"]], content: "" },
    { id: "x", pubkey: "e".repeat(64), kind: 54, created_at: 9, tags: [["title", "Not theirs"], ["audio", "https://b/x.mp3"]], content: "" },
  ])
  assert.equal(s.title, "New")
  assert.equal(s.imageUrl, "https://i/x.png")
  assert.deepEqual(s.episodes.map(e => e.title), ["A2"])
})
