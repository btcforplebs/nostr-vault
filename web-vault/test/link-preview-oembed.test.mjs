// YouTube and Vimeo link previews through their oEmbed (oembed.js), and Settings › Privacy › Load Link Previews.
import test from "node:test"
import assert from "node:assert/strict"
import { fetchOEmbed, oembedFor, vimeoVideo, youTubeThumb, youTubeVideo } from "../src/components/oembed.js"
import { fetchPreview, linkPreviews, preview, resetPreviews, setLinkPreviews } from "../src/components/link-preview.js"
import { PRIVACY_SECTIONS, PRIVACY_SETTERS, privacySwitch } from "../src/screens/settings/privacy-sections.js"
import { helpTopic } from "../src/net/settings-help.js"

const ID = "dQw4w9WgXcQ"
const json = (body, status = 200) => ({ ok: status >= 200 && status < 300, status, json: async () => body })
const memory = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }

// The fixture list the three platforms share (plan §2): [url, id, short].
const YT = [
  [`https://www.youtube.com/watch?v=${ID}`, ID, false],
  [`https://youtube.com/watch?v=${ID}&t=42s`, ID, false],
  [`https://m.youtube.com/watch?v=${ID}`, ID, false],
  [`https://music.youtube.com/watch?v=${ID}&list=x`, ID, false],
  [`https://youtu.be/${ID}?si=abc`, ID, false],
  [`https://www.youtube.com/shorts/${ID}`, ID, true],
  [`https://www.youtube.com/live/${ID}?feature=share`, ID, false],
  [`https://www.youtube.com/embed/${ID}`, ID, false],
  [`https://www.youtube-nocookie.com/embed/${ID}`, ID, false],
]
const NOT_YT = [
  "https://www.youtube.com/", "https://www.youtube.com/@channel", "https://www.youtube.com/watch?v=short", `http://www.youtube.com/watch?v=${ID}`,
  `https://evil.com/watch?v=${ID}`, `https://youtube.com.evil.com/watch?v=${ID}`, `https://www.youtube.com/watch?v=${ID}x`, "", null,
]

test("YouTube video IDs from every link shape, nothing else", () => {
  for (const [u, id, short] of YT) assert.deepEqual(youTubeVideo(u), { id, short }, u)
  for (const u of NOT_YT) assert.equal(youTubeVideo(u), null, String(u))
  assert.equal(youTubeThumb(ID), `https://i.ytimg.com/vi/${ID}/mqdefault.jpg`)
})

test("Vimeo video IDs", () => {
  assert.deepEqual(vimeoVideo("https://vimeo.com/76979871"), { id: "76979871" })
  assert.deepEqual(vimeoVideo("https://player.vimeo.com/video/76979871?h=1"), { id: "76979871" })
  assert.deepEqual(vimeoVideo("https://vimeo.com/channels/staffpicks/76979871"), { id: "76979871" })
  for (const u of ["https://vimeo.com/", "https://vimeo.com/about", "https://notvimeo.com/76979871"]) assert.equal(vimeoVideo(u), null, u)
  assert.equal(oembedFor("https://example.com/a"), null, "only allowlisted providers")
})

test("YouTube: thumbnail from the ID, title + channel from oEmbed, asked with no cookies or referrer", async () => {
  const asked = []
  const get = async (u, o) => { asked.push([u, o]); return json({ title: "Never Gonna Give You Up", author_name: "Rick Astley", thumbnail_url: "https://i.ytimg.com/vi/x/hqdefault.jpg" }) }
  const m = await fetchOEmbed(`https://youtu.be/${ID}`, { fetch: get })
  assert.deepEqual(m, { title: "Never Gonna Give You Up", description: "Rick Astley", image: youTubeThumb(ID), siteName: "YouTube", video: true })
  assert.equal(asked.length, 1)
  assert.equal(asked[0][0], `https://www.youtube.com/oembed?url=${encodeURIComponent(`https://www.youtube.com/watch?v=${ID}`)}&format=json`)
  assert.equal(asked[0][1].credentials, "omit"); assert.equal(asked[0][1].referrerPolicy, "no-referrer"); assert.equal(asked[0][1].mode, "cors")
})

test("YouTube: a failed oEmbed keeps the thumbnail and says YouTube; Shorts are labelled", async () => {
  for (const get of [async () => json({}, 401), async () => { throw new TypeError("CORS") }, async () => ({ ok: true, json: async () => { throw new SyntaxError("x") } })]) {
    assert.deepEqual(await fetchOEmbed(`https://www.youtube.com/watch?v=${ID}`, { fetch: get }), { title: "YouTube", description: null, image: youTubeThumb(ID), siteName: "YouTube", video: true })
  }
  assert.equal((await fetchOEmbed(`https://www.youtube.com/shorts/${ID}`, { fetch: async () => json({ title: "S" }) })).siteName, "YouTube Shorts")
})

test("Vimeo: oEmbed card; failed ask is no preview; a non-https thumbnail is dropped", async () => {
  const m = await fetchOEmbed("https://vimeo.com/76979871", { fetch: async () => json({ title: "The New Vimeo Player", author_name: "Vimeo", thumbnail_url: "https://i.vimeocdn.com/video/452001751-640.jpg" }) })
  assert.deepEqual(m, { title: "The New Vimeo Player", description: "Vimeo", image: "https://i.vimeocdn.com/video/452001751-640.jpg", siteName: "Vimeo", video: true })
  assert.equal(await fetchOEmbed("https://vimeo.com/76979871", { fetch: async () => json({}, 404) }), null)
  assert.equal((await fetchOEmbed("https://vimeo.com/76979871", { fetch: async () => json({ title: "T", thumbnail_url: "http://x/a.jpg" }) })).image, null)
})

test("fetchPreview sends a YouTube link to oEmbed, never to the watch page", async () => {
  const asked = []
  const m = await fetchPreview(`https://www.youtube.com/watch?v=${ID}`, { fetch: async u => { asked.push(u); return json({ title: "T" }) }, enabled: () => true })
  assert.equal(m.title, "T")
  assert.deepEqual(asked.map(u => new URL(u).pathname), ["/oembed"])
})

test("Load Link Previews: on by default; off asks nothing at all and caches nothing", async () => {
  const s = memory()
  assert.equal(linkPreviews(s), true, "default On")
  assert.equal(setLinkPreviews(false, s), false); assert.equal(s.getItem("nv-link-previews"), "0")
  assert.equal(setLinkPreviews(true, s), true); assert.equal(s.getItem("nv-link-previews"), null)

  resetPreviews()
  let calls = 0
  const get = async () => { calls++; return json({ title: "T" }) }
  const url = `https://youtu.be/${ID}`
  assert.equal(await fetchPreview(url, { fetch: get, enabled: () => false }), null)
  assert.equal(await preview(url, { fetch: get, enabled: () => false }), null)
  assert.equal(calls, 0, "off: no request")
  assert.equal((await preview(url, { fetch: get, enabled: () => true })).title, "T", "turned back on: the off answer wasn't cached")
  assert.equal(calls, 1)
  resetPreviews()
})

test("Settings › Privacy has the Load Link Previews switch, live, with its help words", () => {
  const s = PRIVACY_SECTIONS.find(x => x.key === "linkPreviews")
  assert.ok(s); assert.equal(s.title, "Load Link Previews")
  assert.match(s.note, /That site sees your IP address/)
  assert.deepEqual(privacySwitch(s, { linkPreviews: () => true }), { on: true, can: true })
  assert.deepEqual(privacySwitch(s, { linkPreviews: () => false }), { on: false, can: true })
  assert.equal(typeof PRIVACY_SETTERS.linkPreviews, "function")
  assert.equal(s.info, undefined, "no (i) until the iPhone has its words (settings-help.js is word for word SettingsHelp.swift)")
  assert.equal(helpTopic("privacy.linkPreviews"), null)
})
