// F4 P1-W (net/audio-publish.js): one upload, then BUD-04 mirror to every other public server (upload where a server
// doesn't mirror), and show/episode/song/owner-list events our own readers read back.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { sha256Hex } from "../src/net/upload.js"
import {
  publishAudio, publicServers, audioMime, canPublish, hostedUrls, vaultSkip, VAULT_CAP, SHOW_KEY_ELSEWHERE,
  showEvent, episodeEvent, songEvent, ownerListEvents, addingShow, audioImeta, isAsMe, webPublishBlock,
} from "../src/net/audio-publish.js"
import { nostrShowFrom } from "../src/readers/podcasts/podcast-feed-loader.js"
import { parseSong } from "../src/readers/nostr-music.js"

const me = generateSecretKey(), owner = getPublicKey(me)
const ctxFor = (signs = []) => ({ session: { pubkey: owner }, signer: { signEvent: async t => { signs.push(t); return finalizeEvent(t, me) } } })
const BYTES = [7, 7, 7, 1, 2, 3]
const mp3 = () => new File([new Uint8Array(BYTES)], "ep1.mp3", { type: "" })
const res = (status, body) => ({ ok: status >= 200 && status < 300, status, headers: { get: () => null }, json: async () => body })
const noDuration = async () => 214

// Servers by origin: "upload" takes PUT /upload, "mirror" also takes PUT /mirror, a number answers that status to both.
// `gets(host, n)`: the status its nth download gets (200 if left out).
function net(kinds, calls = [], gets = () => 200) {
  const asked = {}
  return async (url, init) => {
    const u = new URL(url), kind = kinds[u.origin]
    calls.push(`${init.method} ${u.host}${u.pathname}`)
    if (init.method === "HEAD") return res(200, {})
    if (init.method === "GET") {
      assert.equal(init.headers, undefined, "the look isn't signed")
      return res(gets(u.host, asked[u.host] = (asked[u.host] ?? 0) + 1), {})
    }
    if (typeof kind === "number") return res(kind, {})
    const sha = await sha256Hex(new Uint8Array(BYTES))
    if (u.pathname === "/upload") return res(200, { url: `${u.origin}/${sha}.mp3`, sha256: sha })
    if (u.pathname === "/mirror") {
      if (kind !== "mirror") return res(404, {})
      assert.match(JSON.parse(init.body).url, /^https:\/\/a\.example\//)
      return res(200, { url: `${u.origin}/${sha}.mp3`, sha256: sha })
    }
    return res(404, {})
  }
}

test("uploads once, mirrors to the rest, uploads again only where /mirror isn't offered; one signer prompt", async () => {
  const signs = [], calls = []
  const servers = ["https://a.example", "https://b.example", "https://c.example", "fipsmesh://npub1x/", "http://127.0.0.1:3355", "https://192.168.1.4"]
  const out = await publishAudio(mp3(), { ctx: ctxFor(signs), servers, duration: noDuration,
    fetch: net({ "https://a.example": "mirror", "https://b.example": "mirror", "https://c.example": "upload" }, calls) })
  const sha = await sha256Hex(new Uint8Array(BYTES))
  assert.equal(signs.length, 1)
  assert.deepEqual(out.order, ["https://a.example", "https://b.example", "https://c.example"])
  assert.deepEqual(out.urls, ["https://a.example", "https://b.example", "https://c.example"].map(s => `${s}/${sha}.mp3`))
  assert.equal(out.mime, "audio/mpeg")
  assert.equal(out.duration, 214)
  assert.equal(calls.filter(c => c === "PUT a.example/upload").length, 1)
  assert.ok(calls.includes("PUT b.example/mirror") && !calls.includes("PUT b.example/upload"))
  assert.ok(calls.includes("PUT c.example/mirror") && calls.includes("PUT c.example/upload"))
  assert.ok(!calls.some(c => c.includes("127.0.0.1") || c.includes("192.168")))
})

test("a refused first server moves the upload to the next; a refusing mirror is a ❌ row, not a failure", async () => {
  const out = await publishAudio(mp3(), { ctx: ctxFor(), servers: ["https://x.example", "https://a.example", "https://d.example"], duration: noDuration,
    fetch: net({ "https://x.example": 413, "https://a.example": "mirror", "https://d.example": 401 }) })
  assert.equal(out.rows["https://x.example"].state, "failed")
  assert.equal(out.rows["https://d.example"].state, "failed")
  assert.equal(out.urls.length, 1)
  assert.ok(canPublish(out.rows))
})

test("nothing public or nobody takes it: it throws with the reasons", async () => {
  await assert.rejects(publishAudio(mp3(), { ctx: ctxFor(), servers: ["http://localhost:1"], duration: noDuration, fetch: net({}) }), /public https/)
  await assert.rejects(publishAudio(mp3(), { ctx: ctxFor(), servers: ["https://x.example"], duration: noDuration, fetch: net({ "https://x.example": 500 }) }), /No media server took it/)
  await assert.rejects(publishAudio(new File([new Uint8Array([1])], "a.txt"), { ctx: ctxFor(), servers: ["https://a.example"], fetch: net({}) }), /audio/)
})

test("a server answering with another hash or a private link is not used", async () => {
  const fetch = async (url, init) => (init.method === "HEAD" ? res(200, {}) : res(200, { url: "https://a.example/zz.mp3", sha256: "00" }))
  await assert.rejects(publishAudio(mp3(), { ctx: ctxFor(), servers: ["https://a.example"], duration: noDuration, fetch }), /different file/)
  const sha = await sha256Hex(new Uint8Array(BYTES))
  const lan = async (url, init) => (init.method === "HEAD" ? res(200, {}) : res(200, { url: `https://10.0.0.2/${sha}.mp3`, sha256: sha }))
  await assert.rejects(publishAudio(mp3(), { ctx: ctxFor(), servers: ["https://a.example"], duration: noDuration, fetch: lan }), /no public link/)
})

const A = "https://a.example", B = "https://b.example", X = "https://x.example"
const send = (servers, kinds, gets, o = {}) => {
  const calls = [], waits = []
  return { calls, waits, out: publishAudio(mp3(), { ctx: ctxFor(), servers, duration: noDuration, wait: async ms => { waits.push(ms) }, fetch: net(kinds, calls, gets), ...o }) }
}

test("a first server that says yes and has no file: the next one gets the upload, and its link is the one copied", async () => {
  const { out, calls, waits } = send([X, A, B], { [X]: "mirror", [A]: "mirror", [B]: "mirror" }, host => (host === "x.example" ? 404 : 200))
  const r = await out
  assert.deepEqual(r.urls.map(u => new URL(u).origin), [A, B])
  assert.match(r.rows[X].reason, /link doesn't load/)
  assert.ok(calls.includes("PUT b.example/mirror") && !calls.includes("PUT x.example/mirror"))
  assert.equal(waits.reduce((a, b) => a + b, 0), 5000)
})

test("a copy that isn't there is left out of the event, whether mirrored or uploaded", async () => {
  for (const kind of ["mirror", "upload"]) {
    const r = await send([A, B], { [A]: "mirror", [B]: kind }, host => (host === "b.example" ? 410 : 200)).out
    assert.deepEqual(r.urls.map(u => new URL(u).origin), [A], kind)
    assert.equal(r.rows[B].state, "failed")
    assert.ok(!JSON.stringify(songEvent({ d: "s", title: "S", audio: r })).includes("b.example"))
  }
})

test("no server has the file: it throws, so there is nothing to publish", async () => {
  await assert.rejects(send([A, B], { [A]: "mirror", [B]: "mirror" }, () => 404).out, /No media server took it\. a\.example: said it took the file, but the link doesn't load · b\.example: said/)
})

test("a slow server's file, or no telling (503, blocked): it counts", async () => {
  const slow = send([A], { [A]: "mirror" }, (_, n) => (n < 3 ? 404 : 200))
  assert.ok(canPublish((await slow.out).rows)); assert.deepEqual(slow.waits, [1000, 1500])
  for (const gets of [() => 503, () => { throw new TypeError("Failed to fetch") }]) {
    const r = send([A], { [A]: "mirror" }, gets)
    assert.ok(canPublish((await r.out).rows)); assert.deepEqual(r.waits, [])
  }
})

test("Stop while the link is asked for ends it", async () => {
  const stop = new AbortController()
  const r = send([X, A], { [X]: "mirror", [A]: "mirror" }, () => 404, { signal: stop.signal, wait: async () => stop.abort() })
  await assert.rejects(r.out, { name: "AbortError" })
  assert.ok(!r.calls.some(c => c.startsWith("PUT a.example")))
})

test("plan rules", () => {
  assert.deepEqual(publicServers(["https://a.example/", "https://A.example", "https://100.70.1.2", "https://box.local", "https://n.fips", "wss://r.example"]), ["https://a.example"])
  assert.equal(audioMime("Song.FLAC"), "audio/flac")
  assert.equal(audioMime("x.jpg"), null)
  assert.equal(vaultSkip(VAULT_CAP), null)
  assert.match(vaultSkip(VAULT_CAP + 1), /256 MB/)
  assert.deepEqual(hostedUrls(["a", "b"], { a: { state: "failed" }, b: { state: "done", url: "u" } }), ["u"])
  assert.match(SHOW_KEY_ELSEWHERE, /phone or a box/)
})

const audio = { urls: ["https://a.example/f.mp3", "https://b.example/f.mp3"], mime: "audio/mpeg", sha256: "ab".repeat(32), size: 1234, duration: 214 }
const sign = t => finalizeEvent({ ...t, created_at: 1_800_000_000 }, me)

test("an as-me show + episode read back through nostrShowFrom; the account is never its own host", () => {
  const show = sign(showEvent({ title: "Sand In The Streets", description: "Volleyball", image: "https://i.example/a.jpg", owner, guid: "0f0e", categories: ["Sports"] }))
  const ep = sign(episodeEvent({ title: "Ep 1", notes: "notes", audio, publishedAt: 1_799_000_000, guid: "e1" }))
  const got = nostrShowFrom(owner, [show, ep, ...ownerListEvents([owner]).map(sign)])
  assert.equal(got.title, "Sand In The Streets")
  assert.deepEqual([got.hosts, got.claimedHosts], [[], []])
  assert.equal(got.episodes.length, 1)
  assert.equal(got.episodes[0].audioUrl, audio.urls[0])
  assert.equal(got.episodes[0].duration, 214)
  assert.equal(got.episodes[0].published, 1_799_000_000)
  assert.deepEqual(ep.tags.find(t => t[0] === "imeta"), audioImeta(audio))
  assert.ok(audioImeta(audio).includes("fallback https://b.example/f.mp3"))
})

test("a show-key show: verified by my 10064/10164 when they list it, claimed when they don't", () => {
  const sk = generateSecretKey(), showPk = getPublicKey(sk)
  const show = finalizeEvent({ ...showEvent({ title: "S", owner, guid: "g" }), created_at: 1_800_000_000 }, sk)
  const lists = ownerListEvents(addingShow(showPk, [])).map(sign)
  assert.deepEqual(lists.map(e => e.kind), [10064, 10164])
  assert.deepEqual(nostrShowFrom(showPk, [show, ...lists]).hosts, [owner])
  const empty = nostrShowFrom(showPk, [show, ...ownerListEvents([]).map(sign)])
  assert.deepEqual([empty.hosts, empty.claimedHosts], [[], [owner]])
})

test("the web signs as-me shows only; a show-key show says publish from the phone or a box", () => {
  assert.ok(isAsMe(owner.toUpperCase(), owner))
  assert.equal(webPublishBlock(owner, owner), null)
  assert.match(webPublishBlock("ab".repeat(32), owner), /phone or a box/)
  assert.equal(isAsMe(owner, ""), false)
})

test("addingShow keeps every show already listed, once", () => {
  assert.deepEqual(addingShow("BB", ["aa", "bb"]), ["aa", "bb"])
})

test("a song reads back through the Music tab's parseSong with its mirror as fallback", () => {
  const s = parseSong(sign(songEvent({ d: "d1", title: "Tide", artist: "Logen", genres: ["Techno"], audio })))
  assert.equal(s.title, "Tide")
  assert.equal(s.artist, "Logen")
  assert.equal(s.audioUrl, audio.urls[0])
  assert.deepEqual(s.fallbacks, [audio.urls[1]])
  assert.equal(s.duration, 214)
})
