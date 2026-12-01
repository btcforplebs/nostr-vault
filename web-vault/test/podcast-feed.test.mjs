// Audio plan B4 (web): one show's RSS read in the browser. Twin of Android PodcastFeedTest.kt / iPhone
// PodcastFeedTests.swift, plus the broken-feed cases the hand-written XML reader has to survive.
import { test } from "node:test"
import assert from "node:assert/strict"
import { npubEncode } from "nostr-tools/nip19"
import {
  durationSeconds, episodeAudioUrl, episodePodcastId, feedDate, feedId, firstNpub, MAX_FEED_CHARS, parseFeed, playableEpisodes,
} from "../src/readers/podcasts/podcast-feed.js"
import { episodeId, showId } from "../src/readers/podcasts/podcast-id.js"

const npub = npubEncode("07".repeat(32))
const other = npubEncode("09".repeat(32))

const feed = (channel, items = "", itunesPrefix = "itunes") => `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:${itunesPrefix}="http://www.itunes.com/dtds/podcast-1.0.dtd"
     xmlns:podcast="https://podcastindex.org/namespace/1.0"
     xmlns:content="http://purl.org/rss/1.0/modules/content/"
     xmlns:atom="http://www.w3.org/2005/Atom">
<channel>
${channel}
${items}
</channel>
</rss>`

test("reads the show and its episodes", () => {
  const f = parseFeed(feed(`
    <title>Bitcoin &amp; Friends</title>
    <link>https://show.example</link>
    <atom:link href="https://feeds.example/rss" rel="self"/>
    <description><![CDATA[A <b>weekly</b> show.]]></description>
    <language>en</language>
    <itunes:author>Host Name</itunes:author>
    <image><url>https://img.example/rss.jpg</url></image>
    <itunes:image href="https://img.example/itunes.jpg"/>
    <podcast:guid>917393e3-1b1e-5cef-ace4-edaa54e1f810</podcast:guid>
    <podcast:medium>Podcast</podcast:medium>
    <podcast:license>cc-by-4.0</podcast:license>
    <podcast:value type="lightning" method="keysend">
      <podcast:valueRecipient name="Host" type="node" address="02abc" split="90"/>
      <podcast:valueRecipient name="App" type="lnaddress" address="a@b.c" split="10" fee="true"/>
    </podcast:value>`, `
    <item>
      <title>Episode 2</title>
      <guid isPermaLink="false">https://show.example/ep/2/</guid>
      <pubDate>Tue, 17 Nov 2026 10:00:00 +0000</pubDate>
      <enclosure url="https://media.example/2.mp3" type="audio/mpeg" length="48000000"/>
      <itunes:duration>1:02:03</itunes:duration>
      <itunes:season>3</itunes:season>
      <itunes:episode>2</itunes:episode>
      <itunes:image href="https://img.example/2.jpg"/>
      <podcast:chapters url="https://show.example/2.json" type="application/json+chapters"/>
      <podcast:transcript url="https://show.example/2.vtt" type="text/vtt"/>
      <podcast:value type="lightning"><podcast:valueRecipient type="node" address="item" split="1"/></podcast:value>
      <itunes:summary>Summary only</itunes:summary>
    </item>
    <item>
      <title>Episode 1</title>
      <guid>ep-1</guid>
      <pubDate>Mon, 9 Nov 2026 10:00:00 GMT</pubDate>
      <enclosure url="https://media.example/1.mp3?a=1&amp;b=2" type="audio/mpeg" length="0"/>
      <itunes:duration>3600</itunes:duration>
      <description>Plain description</description>
    </item>`), "https://feeds.example/rss")
  assert.equal(f.title, "Bitcoin & Friends")
  assert.equal(f.link, "https://show.example")
  assert.equal(f.summary, "A <b>weekly</b> show.")
  assert.equal(f.author, "Host Name")
  assert.equal(f.language, "en")
  assert.equal(f.imageUrl, "https://img.example/itunes.jpg", "itunes:image wins over <image><url>")
  assert.equal(f.medium, "podcast")
  assert.equal(f.license, "cc-by-4.0")
  assert.deepEqual(feedId(f), showId("917393e3-1b1e-5cef-ace4-edaa54e1f810"))
  assert.equal(f.isBlocked, false)
  assert.deepEqual(f.valueRecipients.map(r => r.address), ["02abc", "a@b.c"], "item-level value is not the show's")
  assert.equal(f.valueRecipients[1].isFee, true)
  assert.equal(f.valueRecipients[0].split, 90)

  assert.equal(f.episodes.length, 2)
  const [e2, e1] = f.episodes
  assert.equal(e2.title, "Episode 2")
  assert.deepEqual(episodePodcastId(e2), episodeId("https://show.example/ep/2/"))
  assert.equal(episodeAudioUrl(e2), "https://media.example/2.mp3")
  assert.equal(e2.enclosureType, "audio/mpeg")
  assert.equal(e2.enclosureLength, 48_000_000)
  assert.equal(e2.duration, 3723)
  assert.equal(e2.season, 3)
  assert.equal(e2.episodeNumber, 2)
  assert.equal(e2.imageUrl, "https://img.example/2.jpg")
  assert.equal(e2.chaptersUrl, "https://show.example/2.json")
  assert.equal(e2.transcriptUrl, "https://show.example/2.vtt")
  assert.equal(e2.summary, "Summary only")
  assert.equal(e2.published, 1_794_909_600)

  assert.equal(e1.enclosureLength, null, "length 0 means unknown")
  assert.equal(e1.enclosureUrl, "https://media.example/1.mp3?a=1&b=2", "entities in attributes decode")
  assert.equal(e1.duration, 3600)
  assert.equal(e1.summary, "Plain description")
  assert.ok(e1.published, "GMT and a one-digit day still parse")
  assert.deepEqual(playableEpisodes(f).map(e => e.title), ["Episode 2", "Episode 1"])
})

test("a feed with no podcast:guid takes the UUIDv5 of its URL", () => {
  const f = parseFeed(feed("<title>X</title>"), "https://podnews.net/rss")
  assert.equal(f.declaredGuid, null)
  assert.equal(f.guid, "9b024349-ccf0-5f69-a609-6b82873eab3c")
  assert.equal(feedId(parseFeed(feed("<title>X</title>"))), null)
})

test("itunes:block blocks the show", () => {
  assert.equal(parseFeed(feed("<title>X</title><itunes:block>Yes</itunes:block>")).isBlocked, true)
})

test("an unbounded podcast:block blocks; a slugged one names another service", () => {
  assert.equal(parseFeed(feed("<title>X</title><podcast:block>yes</podcast:block>")).isBlocked, true)
  assert.equal(parseFeed(feed(`<title>X</title><podcast:block id="google">yes</podcast:block><podcast:block id="amazon">yes</podcast:block>`)).isBlocked, false)
  assert.equal(parseFeed(feed("<title>X</title><podcast:block>no</podcast:block>")).isBlocked, false)
})

test("blocked or silent episodes aren't playable; a guid-less one plays with nothing to comment on", () => {
  const f = parseFeed(feed("<title>X</title>", `
    <item><title>Blocked</title><guid>b</guid><enclosure url="https://m/b.mp3"/><itunes:block>yes</itunes:block></item>
    <item><title>No audio</title><guid>n</guid></item>
    <item><title>FTP</title><guid>f</guid><enclosure url="ftp://m/f.mp3"/></item>
    <item><title>No guid</title><enclosure url="https://m/g.mp3"/></item>`))
  assert.equal(f.episodes.length, 4)
  assert.deepEqual(playableEpisodes(f).map(e => e.title), ["No guid"])
  assert.equal(episodePodcastId(playableEpisodes(f)[0]), null)
})

test("an odd iTunes prefix still reads, bound or not", () => {
  const f = parseFeed(feed("<title>X</title><it:author>Odd</it:author><it:block>yes</it:block>", "", "it"))
  assert.equal(f.author, "Odd")
  assert.equal(f.isBlocked, true)
  const loose = parseFeed(`<rss><channel><title>Y</title><ITUNES:author>Loose</ITUNES:author></channel></rss>`)
  assert.equal(loose.author, "Loose")
})

test("npub link order: socialInteract, then nostr person hrefs, then owner/description", () => {
  const social = parseFeed(feed(`<title>X</title><description>find me at ${other}</description>
    <podcast:socialInteract protocol="nostr" accountId="${npub}" uri="nostr:${npub}"/>`))
  assert.equal(social.linkedNpub, npub, "socialInteract beats the description")
  const person = parseFeed(feed(`<title>X</title>
    <podcast:person href="https://example.com/${other}">Not nostr</podcast:person>
    <podcast:person href="https://njump.me/${npub}">Host</podcast:person>`))
  assert.equal(person.linkedNpub, npub, "only nostr:/njump hrefs count")
  const owner = parseFeed(feed(`<title>X</title><itunes:owner><itunes:name>Host ${npub.toUpperCase()}</itunes:name></itunes:owner>`))
  assert.equal(owner.linkedNpub, npub)
})

test("an npub with a bad checksum is ignored", () => {
  const broken = npub.slice(0, -1) + (npub.endsWith("q") ? "p" : "q")
  assert.equal(firstNpub(`x ${broken} y`), null)
  assert.equal(firstNpub(`x ${npub} y`), npub)
})

test("non-feeds and oversize text are refused", () => {
  assert.equal(parseFeed("not xml"), null)
  assert.equal(parseFeed("<html><body/></html>"), null)
  assert.equal(parseFeed(null), null)
  assert.equal(parseFeed(" ".repeat(MAX_FEED_CHARS + 1)), null)
})

test("duration and date shapes", () => {
  assert.equal(durationSeconds("62:03"), 3723)
  assert.equal(durationSeconds("3600.7"), 3600)
  assert.equal(durationSeconds("1:2:3:4"), null)
  assert.equal(durationSeconds("abc"), null)
  assert.ok(feedDate("Tue, 17 Nov 2026 10:00:00 EST"))
  assert.ok(feedDate("17 Nov 2026 10:00:00 +0100"))
  assert.equal(feedDate("2026-11-17T10:00:00Z"), 1_794_909_600)
  assert.equal(feedDate("yesterday"), null)
  assert.equal(feedDate("1"), null)
  assert.equal(feedDate("Fri, 17 Nov 2026 10:00:00 +0000"), 1_794_909_600, "a wrong weekday still parses")
})

test("declared entities are never expanded", () => {
  const f = parseFeed(`<?xml version="1.0"?>
<!DOCTYPE rss [<!ENTITY x SYSTEM "file:///etc/hosts"><!ENTITY big "aaaaaaaaaa">]>
<rss version="2.0"><channel><title>T&x;&big;</title></channel></rss>`)
  assert.equal(f.title, "T")
})

test("a broken feed keeps what it can: stray &, a < in text, a stray end tag, cut off mid-item", () => {
  const f = parseFeed(`<rss><channel><title>Tom & Jerry <3</title></bogus>
<item><title>One</title><guid>1</guid><enclosure url="https://m/1.mp3"/></item>
<item><title>Two</title><guid>2</guid><enclosure url="https://m/2.mp3"/></item>
<item><title>Thr`)
  assert.equal(f.title, "Tom & Jerry <3")
  assert.deepEqual(f.episodes.map(e => e.title), ["One", "Two"], "the half item at the cut is dropped")
  assert.equal(parseFeed(`<rss><channel><item><title>x</title>`), null, "cut off with no show title: nothing")
})

test("comments, processing instructions and unclosed items around real ones", () => {
  const f = parseFeed(feed(`<title>X</title><!-- <title>Not this</title> -->`, `<?php echo 1 ?>
    <item><title><![CDATA[Ep & <i>1</i>]]></title><guid>&#x31;&#50;</guid><enclosure url='https://m/1.mp3' type="audio/mpeg"/></item>`))
  assert.equal(f.title, "X")
  assert.equal(f.episodes[0].title, "Ep & <i>1</i>")
  assert.equal(f.episodes[0].guid, "12")
})
