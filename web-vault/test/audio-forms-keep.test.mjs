// The song, episode and show forms: nothing written is lost by leaving, no cover is left behind, a failed file can be
// picked again, and a show whose list didn't go out can be finished.
import test from "node:test"
import assert from "node:assert/strict"
import { draw, settle } from "./support/screen.mjs"
import "./support/no-network.mjs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { publishAudio } from "../src/net/audio-publish.js"
import { showTemplates, publishShow, EMPTY_SHOW } from "../src/screens/podcasts/podcast-publish.js"

const { SongPublishScreen } = await import("../src/screens/song/SongPublishScreen.jsx")
const { PodcastEpisodeScreen } = await import("../src/screens/podcasts/PodcastEpisodeScreen.jsx")
const { PodcastShowScreen } = await import("../src/screens/podcasts/PodcastShowScreen.jsx")
const { PictureField } = await import("../src/screens/podcasts/PodcastFields.jsx")

const SERVERS = finalizeEvent({ kind: 10063, created_at: 1, content: "", tags: [["server", "https://a.example"]] }, generateSecretKey())
function account() {
  const sk = generateSecretKey(), pubkey = getPublicKey(sk)
  const servers = finalizeEvent({ kind: SERVERS.kind, created_at: 1, content: "", tags: SERVERS.tags }, sk)
  return { sk, pubkey, session: { pubkey }, account: { relays: { write: [], read: [] } }, signer: { signEvent: async t => finalizeEvent(t, sk) },
    vault: { outbox: { query: async () => [servers], event: async () => ({ ok: true }) } } }
}
const field = (c, name) => c.root.all(n => n.attributes.name === name)[0]
const files = c => c.root.all(n => n.localName === "input" && n.attributes.type === "file")
/** Media servers: `gate` holds every answer, `ok` says whether they take it. */
function server(t, { ok = true, gate = null } = {}) {
  const { fetch, XMLHttpRequest } = globalThis
  t.after(() => { globalThis.fetch = fetch; globalThis.XMLHttpRequest = XMLHttpRequest })
  globalThis.XMLHttpRequest = undefined
  globalThis.fetch = async (url, { method, body } = {}) => {
    if (method === "HEAD") return { ok: true, status: 200, headers: { get: () => null } }
    await gate
    const hash = Buffer.from(await crypto.subtle.digest("SHA-256", body)).toString("hex")
    return ok ? { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ sha256: hash, url: `https://a.example/${hash}`, type: "audio/mpeg" }) } : { ok: false, status: 400, headers: { get: () => "no" }, json: async () => ({}) }
  }
}
const mp3 = () => new File([new Uint8Array([1, 2])], "my-song.mp3", { type: "audio/mpeg" })
async function pick(c, input, file) { input.files = [file]; input.value = "C:\\fakepath\\x"; await c.fire(input, "change"); await settle() }

test("a song form left and opened again has its words and its uploaded file; another account's doesn't", async t => {
  server(t)
  const ctx = account(), c = await draw(SongPublishScreen, { ctx })
  await pick(c, files(c)[0], mp3())
  await c.type(field(c, "artist"), "Tara")
  c.unmount()
  const d = await draw(SongPublishScreen, { ctx })
  assert.equal(field(d, "artist").value, "Tara"); assert.equal(field(d, "title").value, "my song")
  assert.match(d.text(), /my-song\.mp3/)
  assert.equal(d.button("Publish song").disabled, false)
  d.unmount()
  const e = await draw(SongPublishScreen, { ctx: account() })
  assert.equal(field(e, "artist").value, "")
  e.unmount()
})

test("an episode is still there after Edit show, and the show's changes after a look elsewhere", async () => {
  const ctx = account()
  const show = finalizeEvent({ ...showTemplates({ ...EMPTY_SHOW, title: "Sand Talk" }, ctx.pubkey, { guid: "g" })[0], created_at: 1 }, ctx.sk)
  const find = async () => ({ show, list: null, slot: "taken", listKnown: true })
  const c = await draw(PodcastEpisodeScreen, { ctx, find })
  await c.type(field(c, "notes"), "two pages of notes")
  c.unmount()
  const s = await draw(PodcastShowScreen, { ctx, find })
  assert.equal(field(s, "title").value, "Sand Talk")
  await s.type(field(s, "description"), "New words")
  s.unmount()
  const s2 = await draw(PodcastShowScreen, { ctx, find })
  assert.equal(field(s2, "description").value, "New words"); assert.equal(field(s2, "title").value, "Sand Talk")
  s2.unmount()
  const d = await draw(PodcastEpisodeScreen, { ctx, find })
  assert.equal(field(d, "notes").value, "two pages of notes")
  d.unmount()
})

test("Publish waits for a cover still uploading, and stops for one that failed until it's removed", async t => {
  let go
  server(t); const ctx = account(), c = await draw(SongPublishScreen, { ctx })
  await pick(c, files(c)[0], mp3())
  assert.equal(c.button("Publish song").disabled, false)
  server(t, { ok: false, gate: new Promise(r => { go = r }) })
  await pick(c, files(c)[1], new File(["p"], "c.png", { type: "image/png" }))
  assert.equal(c.button("Publish song").disabled, true)
  assert.match(c.text(), /Wait for the picture to finish uploading\./)
  go(); await settle(8)
  assert.match(c.text(), /The picture didn't upload\. Choose it again or remove it\./)
  assert.equal(c.button("Publish song").disabled, true)
  await c.press("Remove")
  assert.equal(c.button("Publish song").disabled, false)
  c.unmount()
})

test("the file field is emptied after a pick, so the same file can be picked again", async t => {
  server(t, { ok: false })
  const ctx = account(), c = await draw(SongPublishScreen, { ctx })
  await pick(c, files(c)[0], mp3())
  assert.equal(files(c)[0].value, "")
  c.unmount()
  const p = await draw(PictureField, { ctx, label: "x", value: "", onChange() {} })
  await pick(p, files(p)[0], new File(["p"], "c.png", { type: "image/png" }))
  assert.equal(files(p)[0].value, "")
  p.unmount()
})

test("a new show whose list didn't go out: Publish again sends both, with the same guid", async () => {
  const ctx = account(), sent = []
  let show = null, listsOk = false
  const find = async () => ({ show, list: null, slot: show ? "taken" : "free", listKnown: true })
  const publish = async (_c, tpl) => {
    if (tpl.kind !== 10154 && !listsOk) throw new Error("no relay")
    const event = finalizeEvent(tpl, ctx.sk); sent.push(event); if (tpl.kind === 10154) show = event
    return { event }
  }
  const c = await draw(PodcastShowScreen, { ctx, find, publish: (x, form, found) => publishShow(x, form, found, { publish, find }) })
  await c.type(field(c, "title"), "New Show")
  await c.fire(c.first("form"), "submit")
  assert.match(c.text(), /Save again to fix it/)
  listsOk = true
  await c.fire(c.first("form"), "submit")
  assert.deepEqual(sent.map(e => e.kind), [10154, 10154, 10064, 10164])
  const guid = e => e.tags.find(x => x[0] === "i")[1]
  assert.equal(guid(sent[0]), guid(sent[1]))
  c.unmount()
})

test("editing a show keeps its guests, other hosts and its own text", () => {
  const me = "a".repeat(64), base = showTemplates({ ...EMPTY_SHOW, title: "T" }, me, { guid: "g" })[0]
  const previous = { ...base, content: "about us", tags: [...base.tags, ["p", "b".repeat(64), "guest"], ["p", "c".repeat(64), "host"]] }
  const [out] = showTemplates({ ...EMPTY_SHOW, title: "T2" }, me, { guid: "g", previous })
  assert.equal(out.content, "about us")
  assert.deepEqual(out.tags.filter(x => x[0] === "p"), [["p", me, "host"], ["p", "b".repeat(64), "guest"], ["p", "c".repeat(64), "host"]])
})

test("a media server that never answers is a failed row; the one that has the file is enough", async () => {
  const ctx = account(), rows = []
  const fetch = async (url, { method, body } = {}) => {
    if (url.startsWith("https://b.example")) return new Promise(() => {})
    if (method === "HEAD") return { ok: true, status: 200, headers: { get: () => null } }
    const sha256 = Buffer.from(await crypto.subtle.digest("SHA-256", body)).toString("hex")
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ sha256, url: `https://a.example/${sha256}` }) }
  }
  const limits = { precheck: 30, upload: () => 30, mirror: () => 30 }
  const out = await publishAudio(mp3(), { ctx, servers: ["https://b.example", "https://a.example", "https://b.example/2"], fetch, duration: async () => 1, limits, onRows: r => rows.push(r) })
  assert.equal(out.urls.length, 1)
  assert.equal(out.rows["https://b.example"].state, "failed")
  assert.deepEqual(out.rows["https://b.example/2"], { state: "failed", reason: "No answer in time" })
})
