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
const { scrubMesh } = await import("../src/security/href-guard.js") // installs the hook every element goes through
const { MdImage } = await import("../src/readers/Markdown.jsx")
const { longFormMeta } = await import("../src/readers/longform.js")
const { playableUrl } = await import("../src/readers/live.js")
const { loadOriginal, sizeOf } = await import("../src/net/media-engine.js")
const { fetchVerified } = await import("../src/net/blossom-uri.js")
const { fetchHtree } = await import("../src/net/htree.js")
const { probeImage } = await import("../src/net/emoji-links.js")
const { fetchableUrl } = await import("../src/readers/podcasts/podcast-feed-loader.js")
const { blockedUrl } = await import("../src/napplet/fetch-policy.js")
const player = await import("../src/readers/player.js")
const { httpsUrl } = await import("../thread-page/page.js")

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

test("a page opened at its own .fips address still draws its own files", () => {
  const had = Object.getOwnPropertyDescriptor(globalThis, "location")
  Object.defineProperty(globalThis, "location", { value: { host: HOST }, configurable: true })
  try {
    assert.deepEqual(scrubMesh({ type: "img", props: { src: `http://${HOST}/a.jpg` } }), [])
    assert.deepEqual(scrubMesh({ type: "img", props: { src: `http://${HOST}:8080/a.jpg` } }), ["src"])
  } finally { if (had) Object.defineProperty(globalThis, "location", had); else delete globalThis.location }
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
  const set = []
  const a = { paused: true, addEventListener() {}, removeAttribute() {}, load() {}, pause() {}, play() { return Promise.resolve() }, set src(v) { set.push(v) } }
  player.element(() => a)
  player.playList([{ id: "1", title: "t", artist: "a", mediaUrl: `https://${HOST}/a.mp3` }], 0)
  assert.deepEqual(set, [])
  assert.match(player.playerState().error, /didn't load/)
  player.playList([{ id: "2", title: "t", artist: "a", mediaUrl: "https://example.com/a.mp3" }], 0)
  assert.deepEqual(set, ["https://example.com/a.mp3"])
})

test("the shared post, profile and group pages take no .fips picture", () => {
  assert.equal(httpsUrl(MESH[0]), null)
  assert.equal(httpsUrl(WEB), WEB)
})
