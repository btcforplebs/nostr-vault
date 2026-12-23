// A podcast boost post gets a Play row, as on the phones (BoostNoteTests.swift has the same notes): what counts as a
// boost, where its episode is found, and what stays a link.
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { h, render } from "preact"
import { boostedItem, findBoost, ownsLink, sentenceTarget } from "../src/readers/podcasts/boost-note.js"
import { findEpisode, readEpisode } from "../src/readers/podcasts/boost-lookup.js"
import { feedLink, parseOpenGraph } from "../src/components/link-preview.js"
import { onReveal, revealEpisode, savedAudioTab, takeReveal } from "../src/readers/audio-tabs.js"

// Just enough DOM for preact (as profile-paging.test.mjs), and its HTML.
class Node {
  constructor(t, l) { this.nodeType = t; this.localName = l; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {} }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) { n.parentNode?.removeChild(n); const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener() {}
  removeEventListener() {}
  get html() { return this.nodeType === 3 ? this.data : `<${this.localName}${Object.entries(this.attributes).map(([k, v]) => ` ${k}="${v}"`).join("")}>${this.childNodes.map(c => c.html).join("")}</${this.localName}>` }
}
globalThis.document = { createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n), createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }) }
const renderToString = v => { const el = document.createElement("div"); render(v, el); const out = el.childNodes.map(c => c.html).join(""); render(null, el); return out }

const ITEM = "ec63b782-0781-4268-bd47-753cc8467a81", SHOW = "1d384fbd-19e7-593c-a236-b070b454c03b"
const FEED = "https://feeds.fountain.fm/Y3LcNBS2ko70VB7pwefK" // its GUID is the UUIDv5 of this address
const PAGE = `https://onlyboosts.social/episode/${ITEM}`
const content = `https://onlyboosts.social/assets/note-banner-boost-2026-12.png
⚡Just boosted 121 sats 📱 via OnlyBoosts Radio
💬 "digging this track by @haleen"

🎙️ Sense Of Awe • Sense Of Awe
🎵 Sense Of Awe - Haleen
${PAGE}`
const tags = [["t", "boost"], ["r", PAGE], ["i", `podcast:guid:${SHOW}`], ["k", "podcast:guid"], ["i", `podcast:item:guid:${ITEM}`], ["k", "podcast:item:guid"], ["amount", "121000"]]
const boost = findBoost(tags, content)
const audio = "https://cdn.example/a.mp3"
const feedOf = (more = {}) => ({ title: "Sense Of Awe", guid: SHOW, imageUrl: null, episodes: [{ title: "Other", guid: "x", enclosureUrl: audio }, { title: "Sense Of Awe", guid: ITEM, enclosureUrl: audio }], ...more })
const subs = (...urls) => ({ publicItems: [], privateItems: urls.map(url => ({ type: "feed", url })) })
const held = map => url => (map[url] ? { state: "loaded", feed: map[url] } : null)

test("an OnlyBoosts note, tagged and untagged", () => {
  assert.deepEqual([boost.showGuid, boost.itemGuid, boost.pageUrl, boost.label, boost.showTitle, boost.episodeTitle], [SHOW, ITEM, PAGE, "Sense Of Awe - Haleen", "Sense Of Awe", "Sense Of Awe"])
  assert.ok(ownsLink(boost, PAGE.replace("onlyboosts", "OnlyBoosts") + "/"))
  assert.ok(!ownsLink(boost, "https://onlyboosts.social/episode/other"))
  const bare = findBoost([], content)
  assert.deepEqual([bare.showGuid, bare.itemGuid, bare.pageUrl], [null, null, PAGE], "the last link that isn't a picture")
  assert.equal(boostedItem(bare, [{ title: "Sense" }, { title: "sense of awe" }]).title, "sense of awe")
})

test("Boost Me Bitch names only a show; Fountain writes the item first; ordinary notes aren't boosts", () => {
  const bmb = findBoost([["i", "podcast:guid:G", "https://www.boostmebitch.com/?podcast=G"], ["amount", "333000"]], "x user boosted 333 sats to RevDoc Presents: 1996 Buick by Reverend Phifer via BoostMeBitch")
  assert.deepEqual([bmb.showOnly, bmb.label, bmb.pageUrl], [true, "RevDoc Presents: 1996 Buick by Reverend Phifer", "https://www.boostmebitch.com/?podcast=G"])
  assert.equal(boostedItem(bmb, [{ guid: "1" }, { guid: "2" }]).guid, "1")
  assert.equal(sentenceTarget("Reed boosted 100 sats → Various & Assorted"), "Various & Assorted")
  const fountain = findBoost([["i", "podcast:item:guid:I", "https://fountain.fm/episode/1"], ["i", "podcast:guid:S", "https://fountain.fm/show/2"]], "V4V\n\nnostr:nevent1qvzqqqpxqupz")
  assert.deepEqual([fountain.showGuid, fountain.itemGuid, fountain.pageUrl, fountain.label], ["S", "I", "https://fountain.fm/episode/1", null])
  for (const [t, c] of [[[], "Listening to 🎵 great stuff https://example.com"], [[["t", "boost"]], "Just boosted! https://example.com"], [[["t", "boost"], ["i", "podcast:item:guid:x"]], "Just boosted 🎵 Song"],
    [[["i", "podcast:guid:abc"]], "Great show"], [[["t", "boost"], ["r", "http://insecure.example/ep"]], "🎵 Song"], [null, null]]) assert.equal(findBoost(t, c), null, c)
})

test("its feed: one you follow by address, before it is read; the item once it is", () => {
  assert.deepEqual(findEpisode(boost, { subs: subs("https://a.example/f", FEED), stateOf: () => null }), { feedUrl: FEED, art: null, place: "Podcasts" })
  const at = findEpisode(boost, { subs: subs(FEED), stateOf: held({ [FEED]: feedOf() }) })
  assert.deepEqual([at.episode.title, at.episode.show.url, at.place], ["Sense Of Awe", FEED, "Podcasts"])
  assert.equal(findEpisode(boost, { subs: subs(FEED), stateOf: held({ [FEED]: feedOf({ episodes: [] }) }) }), null, "it isn't in the feed: the link stays")
  assert.equal(findEpisode(boost, { subs: subs(FEED), stateOf: () => ({ state: "failed" }) }), null, "the feed can't be read here")
  assert.equal(findEpisode(boost, { stateOf: () => null }), null, "nothing known")
})

test("a feed that only claims the show's GUID never answers for it, unless you follow it", () => {
  const evil = "https://evil.example/f", state = held({ [evil]: feedOf() })
  assert.equal(findEpisode(boost, { found: { feeds: [{ url: evil }], shows: [] }, stateOf: state }), null)
  assert.equal(findEpisode(boost, { subs: subs(evil), stateOf: state }).place, "evil.example", "and then the row names where it plays from")
  assert.equal(findEpisode(boost, { page: { feed: evil }, stateOf: held({ [evil]: feedOf({ guid: "other" }) }) }), null, "a page can't point Play at another show")
})

test("the boost's page names the feed when its site lets a browser read it", async () => {
  const html = `<title>T</title><link rel="alternate" type="application/rss+xml" title="Sense" href="${FEED}" />`
  assert.equal(parseOpenGraph(html, PAGE).feed, FEED)
  assert.equal(feedLink("<link href='/feed.xml' type='application/rss+xml' rel='alternate'>", PAGE), "https://onlyboosts.social/feed.xml")
  assert.equal(feedLink('<link rel="alternate" type="application/rss+xml" href="http://feeds.example/x">', PAGE), null)
  assert.equal(feedLink('<link rel="alternate" type="application/rss+xml" href="https://192.168.1.1/x">', PAGE), null, "never the local network")
  assert.equal(feedLink('<link rel="stylesheet" href="a.css">', PAGE), null)
  const asked = [], state = {}, known = { page: { feed: FEED, image: null }, stateOf: url => held(state)(url) }
  const at = findEpisode(boost, known)
  assert.equal(at.feedUrl, FEED)
  const load = async ref => { asked.push(ref.url); state[ref.url] = feedOf() }
  assert.equal((await readEpisode(boost, at, known, { load })).podcastId.guid, ITEM)
  assert.deepEqual(asked, [FEED])
  assert.equal(await readEpisode(boost, null, known, { load }), null)
})

test("Play opens Audio on Podcasts, at the show and then the episode, once", () => {
  const kv = new Map(), had = Object.getOwnPropertyDescriptor(globalThis, "localStorage")
  Object.defineProperty(globalThis, "localStorage", { configurable: true, value: { getItem: k => kv.get(k) ?? null, setItem: (k, v) => kv.set(k, v) } })
  try {
    let told = 0
    const off = onReveal(() => told++), loc = { hash: "#/feed" }, episode = { title: "E", show: { type: "feed", url: FEED } }
    revealEpisode(episode, loc); off()
    assert.deepEqual([told, loc.hash, savedAudioTab()], [1, "#/feed?feed=music", "podcasts"])
    assert.deepEqual(takeReveal(), [{ type: "show", show: episode.show }, { type: "episode", episode }])
    assert.equal(takeReveal(), null)
  } finally { had ? Object.defineProperty(globalThis, "localStorage", had) : delete globalThis.localStorage }
})

const vite = await createServer({ root: fileURLToPath(new URL("..", import.meta.url)), configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
after(() => vite.close())
test("the row, and the link's card while the episode isn't found; a boost isn't a boost in a private message", async () => {
  const load = p => vite.ssrLoadModule(p)
  const { BoostPlayCard } = await load("/src/readers/podcasts/BoostPlayCard.jsx"), { NoteText } = await load("/src/components/NoteText.jsx")
  const { loadShow } = await load("/src/readers/podcasts/podcast-feed-loader.js"), { subscriptionsState } = await load("/src/readers/podcasts/podcast-subscription-store.js")
  const { cachedPreview, loadPreview } = await load("/src/components/link-preview.js")
  assert.equal(renderToString(h(BoostPlayCard, { boost, fallback: h("i", null, "link") })), "<i>link</i>")
  await loadPreview(PAGE, { fetch: async () => new Response(`<title>T</title><link rel="alternate" type="application/rss+xml" href="${FEED}">`, { headers: { "content-type": "text/html" } }) })
  assert.equal(cachedPreview(PAGE).feed, FEED); assert.equal(subscriptionsState().pubkey, null)
  const row = renderToString(h(BoostPlayCard, { boost, url: PAGE }))
  assert.match(row, /aria-label="Play Sense Of Awe - Haleen, Sense Of Awe · Podcasts"/)
  assert.match(row, new RegExp(`title="Open web page"`))
  assert.equal(renderToString(h(BoostPlayCard, { boost, load: false, fallback: null })), "", "a stranger's note: its page isn't used")
  await loadShow({ type: "feed", url: FEED }, { fetchImpl: async () => new Response("nope", { status: 500 }) })
  assert.equal(renderToString(h(BoostPlayCard, { boost, fallback: h("i", null, "link") })), "<i>link</i>", "its feed didn't load")
  const text = renderToString(h(NoteText, { content, tags, linkCards: true, author: "a".repeat(64) }))
  assert.match(text, /class="link-card/)
  const note = readFileSync(new URL("../src/components/NoteText.jsx", import.meta.url), "utf8")
  assert.match(note, /const boost = linkCards && !dm \? findBoost/)
})
