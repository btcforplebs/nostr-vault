// A .fips picture, video or sound is never loaded by the web app, on any port: the browser would send the name, and
// the npub in it, to DNS with no click at all. Nothing is fetched here; every fetch below is a stand-in that counts.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const asked = []
globalThis.fetch = async url => { asked.push(String(url)); return new Response("x") }
const { h } = await import("preact")
await import("../src/security/href-guard.js") // installs the hook every element goes through
const { MdImage } = await import("../src/readers/Markdown.jsx")
const { longFormMeta } = await import("../src/readers/longform.js")
const { playableUrl } = await import("../src/readers/live.js")
const { engineNet, loadOriginal, sizeOf } = await import("../src/net/media-engine.js")
const { fetchVerified } = await import("../src/net/blossom-uri.js")
const { fetchHtree } = await import("../src/net/htree.js")
const { probeImage } = await import("../src/net/emoji-links.js")
const { fetchableUrl } = await import("../src/readers/podcasts/podcast-feed-loader.js")
const { blockedUrl } = await import("../src/napplet/fetch-policy.js")
const player = await import("../src/readers/player.js")
const { httpsUrl } = await import("../thread-page/page.js")

const { meshAway } = await import("../src/net/mesh-host.js")
const { thumbStore } = await import("../src/net/blossom-thumbs.js")
const { blobSizes } = await import("../src/net/blob-size.js")
const { noteMedia } = await import("../src/net/note-media.js")
const { boxMediaServer } = await import("../src/box/box-media.js")

// One audio element for every test: the player keeps the first it is given.
const songsAsked = []
const fakeAudio = () => ({ paused: true, addEventListener() {}, removeAttribute() {}, load() {}, pause() {}, play() { return Promise.resolve() }, set src(v) { songsAsked.push(v) } })
const HOST = "npub1qqxjlqqqlr465efdc65pdqjzlm0tew3f3ca34u6p4yh6yn0edu6s79wkc6.fips"
const MESH = [`https://${HOST}/a.jpg`, `http://${HOST}:8080/a.jpg`, `https://${HOST.toUpperCase()}:443/a.jpg`]
const WEB = "https://example.com/x.fips.jpg"

test("an article picture: a .fips one is its address as text, with nothing to open full screen", () => {
  for (const url of MESH) {
    const v = MdImage({ url })
    assert.equal(v.type, "p")
    assert.equal(v.props.children, url)
  }
  const web = MdImage({ url: WEB })
  assert.equal(typeof web.type, "function")
  assert.equal(web.props.url, WEB)
})

test("every drawn picture, video and sound: a .fips src or poster is dropped before it reaches the page", () => {
  for (const url of MESH) {
    for (const type of ["img", "video", "audio", "source"]) assert.equal(h(type, { src: url }).props.src, undefined, `${type} ${url}`)
    const v = h("video", { src: WEB, poster: url })
    assert.equal(v.props.src, WEB); assert.equal(v.props.poster, undefined)
    assert.equal(h("a", { href: url }).props.href, undefined)
    assert.equal(h("img", { src: `${url}#t=0.1` }).props.src, undefined)
  }
  for (const src of [WEB, "./icon.svg", "data:image/png;base64,AA", `blob:http://${HOST}/1-2`, undefined]) assert.equal(h("img", { src }).props.src, src)
  assert.equal(h("a", { href: "#/thread/x.fips" }).props.href, "#/thread/x.fips")
})

test("a box opened at its own .fips address: its thumbnail, size, original and song load; another host or port is refused", async () => {
  const had = Object.getOwnPropertyDescriptor(globalThis, "location")
  const at = `http://${HOST}:8080`, sha = c => c.repeat(64)
  Object.defineProperty(globalThis, "location", { value: { origin: at, host: `${HOST}:8080`, protocol: "http:" }, configurable: true })
  const got = []
  const net = async (url, o) => { got.push(String(url)); return new Response(o?.method === "HEAD" ? null : "photo", { headers: { "content-length": "5" } }) }
  const cache = { match: async () => undefined, put: async () => {}, keys: async () => [], delete: async () => {} }
  const thumbs = thumbStore({ cacheStorage: { open: async () => cache }, fetchFn: net, shrink: async b => b })
  const sizes = blobSizes({ storage: null, fetch: net })
  const songs = songsAsked
  player.element(fakeAudio)
  const real = engineNet.fetch
  engineNet.fetch = net
  try {
    assert.equal(boxMediaServer({ box: true }), at)
    const own = `${at}/${sha("a")}`
    assert.ok(await thumbs.get({ kind: "photo", sha256: sha("a"), url: own }), "thumbnail")
    assert.equal(await sizes.size(sha("a"), own), 5, "size")
    assert.equal((await loadOriginal(`${own}.jpg`)).size, 5, "original")
    assert.equal(await sizeOf(`${own}.png`), 5)
    assert.equal(got.length, 4)
    player.playList([{ id: "own", title: "t", artist: "a", mediaUrl: `${own}.mp3` }], 0)
    assert.equal(songs.at(-1), `${own}.mp3`, "song")
    assert.equal(h("img", { src: own }).props.src, own)
    assert.equal(h("a", { href: own }).props.href, own, "the gallery's Open")
    assert.deepEqual(noteMedia([`${own}.jpg`]).map(m => m.url), [`${own}.jpg`])
    assert.equal(meshAway(own), false)
    assert.ok(blockedUrl(own), "a napplet is refused it all the same")

    got.length = 0
    const songsBefore = songs.length
    // The same box on another port or scheme, and another box on the same port.
    for (const o of [`http://${HOST}`, `http://${HOST}:8081`, `https://${HOST}`, "http://npub1other.fips:8080"]) {
      const url = `${o}/${sha("b")}`
      assert.equal(await thumbs.get({ kind: "photo", sha256: sha("b"), url }), null, o)
      assert.equal(await sizes.size(sha("b"), url), null, o)
      await assert.rejects(loadOriginal(`${url}.jpg`), undefined, o)
      assert.equal(await sizeOf(`${url}.jpg`), undefined, o)
      player.playList([{ id: o, title: "t", artist: "a", mediaUrl: `${url}.mp3` }], 0)
      assert.match(player.playerState().error, /didn't load/)
      assert.equal(h("img", { src: url }).props.src, undefined, o)
      assert.equal(h("a", { href: url }).props.href, undefined, o)
      assert.deepEqual(noteMedia([`${url}.jpg`]), [])
      assert.equal(meshAway(url), true)
    }
    assert.deepEqual(got, [])
    assert.equal(songs.length, songsBefore)
  } finally {
    engineNet.fetch = real
    if (had) Object.defineProperty(globalThis, "location", had); else delete globalThis.location
  }
})

test("nothing fetches one: the media engine, Blossom and hashtree servers, emoji, podcast feeds, napplets", async () => {
  asked.length = 0
  for (const url of MESH) {
    await assert.rejects(loadOriginal(url))
    assert.equal(await sizeOf(url), undefined)
    assert.equal(fetchableUrl(url), null)
    assert.ok(blockedUrl(url))
  }
  assert.equal(await fetchVerified({ sha256: "a".repeat(64), ext: "jpg" }, [`https://${HOST}`]), null)
  assert.equal(await fetchHtree({ hash: "a".repeat(64) }, [`https://${HOST}`]), null)
  globalThis.Image = class { set src(v) { asked.push(v) } }
  try { assert.equal(await probeImage(MESH[0]), false) } finally { delete globalThis.Image }
  assert.deepEqual(asked, [])
})

test("article covers and live streams leave a .fips address out", () => {
  const ev = image => ({ kind: 30023, content: "", created_at: 1, pubkey: "b".repeat(64), tags: [["d", "x"], ["image", image]] })
  assert.equal(longFormMeta(ev(MESH[0])).image, null)
  assert.equal(longFormMeta(ev(WEB)).image, WEB)
  const web = "https://live.example/a.m3u8"
  assert.equal(playableUrl([["streaming", `https://${HOST}/a.m3u8`]]), null)
  assert.equal(playableUrl([["streaming", `https://${HOST}/a.m3u8`], ["streaming", web]]), web)
})

test("the player says a .fips song didn't load, and never asks for it", () => {
  player.element(fakeAudio)
  songsAsked.length = 0
  player.playList([{ id: "1", title: "t", artist: "a", mediaUrl: `https://${HOST}/a.mp3` }], 0)
  assert.deepEqual(songsAsked, [])
  assert.match(player.playerState().error, /didn't load/)
  player.playList([{ id: "2", title: "t", artist: "a", mediaUrl: "https://example.com/a.mp3" }], 0)
  assert.deepEqual(songsAsked, ["https://example.com/a.mp3"])
})

test("the shared post, profile and group pages take no .fips picture", () => {
  assert.equal(httpsUrl(MESH[0]), null)
  assert.equal(httpsUrl(WEB), WEB)
})
