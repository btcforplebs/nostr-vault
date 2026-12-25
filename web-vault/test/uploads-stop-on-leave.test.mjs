// A picture picked for a profile, a song, a show or an episode doesn't go up once it's removed or the page is left,
// even when the signer says yes later. And private bookmarks open once the signer is back, relays or not.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { bookmarksState, loadBookmarks } from "../src/net/bookmarks.js"
const { EditProfile } = await import("../src/screens/EditProfile.jsx")
const { SongPublishScreen } = await import("../src/screens/song/SongPublishScreen.jsx")
const { PodcastShowScreen } = await import("../src/screens/podcasts/PodcastShowScreen.jsx")
const { PodcastEpisodeScreen } = await import("../src/screens/podcasts/PodcastEpisodeScreen.jsx")

pool.querySync = async () => []
const picture = () => new File([new Uint8Array([1, 2, 3])], "a.png", { type: "image/png" })
/** An account whose signer holds an upload's permission until `yes()`; `puts` counts what reached the media server. */
function setup(t) {
  const sk = generateSecretKey(), me = getPublicKey(sk), real = [globalThis.fetch, globalThis.XMLHttpRequest]
  t.after(() => { [globalThis.fetch, globalThis.XMLHttpRequest] = real })
  const a = { puts: 0, asked: 0, me, sk, answer: null, yes: async () => { a.answer(); await settle(6) } }
  const kept = [finalizeEvent({ kind: 0, created_at: 5, tags: [], content: JSON.stringify({ name: "sam", picture: "https://old.example/p.png" }) }, sk), finalizeEvent({ kind: 10063, created_at: 5, tags: [["server", "https://a.example"]], content: "" }, sk)]
  const route = { query: async f => kept.filter(e => f.kinds?.includes(e.kind)), event: async () => ({ ok: true }) }
  a.ctx = { session: { pubkey: me, method: "nip07" }, vault: { outbox: route, feed: route }, account: { loaded: true, follows: [], relays: { read: [], write: [], listed: [] } },
    signer: { method: "nip07", crypto: null, signEvent: async e => { if (e.kind === 24242) { a.asked++; await new Promise(r => { a.answer = r }) } return finalizeEvent(e, sk) } } }
  globalThis.XMLHttpRequest = undefined
  globalThis.fetch = async (url, { method, body } = {}) => {
    if (method === "HEAD") return { ok: true, status: 200, headers: { get: () => null } }
    a.puts++
    const sha256 = Buffer.from(await crypto.subtle.digest("SHA-256", body)).toString("hex")
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ sha256, url: `https://a.example/${sha256}`, type: "image/png" }) }
  }
  return a
}
const free = async () => ({ show: null, list: null, slot: "free", listKnown: true })
const files = c => c.root.all(n => n.localName === "input" && n.attributes.type === "file")
const PAGES = [
  ["profile picture", a => draw(EditProfile, { ctx: a.ctx, onClose() {} }), 0],
  ["song cover", a => draw(SongPublishScreen, { ctx: a.ctx }), 1],
  ["show cover", a => draw(PodcastShowScreen, { ctx: a.ctx, find: free }), 0],
  ["episode cover", a => draw(PodcastEpisodeScreen, { ctx: a.ctx, find: async () => ({ show: finalizeEvent({ kind: 10154, created_at: 1, content: "", tags: [["title", "S"]] }, a.sk), list: null, slot: "taken", listKnown: true }) }), 1],
]
async function picked(a, open, n) {
  const c = await open(a); await settle()
  const input = files(c)[n]; input.files = [picture()]
  await c.fire(input, "change"); await settle(6)
  assert.equal(a.asked, 1, "the signer has it")
  return c
}

for (const [name, open, n] of PAGES) {
  test(`${name}: approved after the page is left, it isn't uploaded`, async t => {
    const a = setup(t), c = await picked(a, open, n)
    c.unmount(); await a.yes()
    assert.equal(a.puts, 0)
  })
  test(`${name}: approved while the page is open, it is`, async t => {
    const a = setup(t), c = await picked(a, open, n)
    await a.yes(); assert.equal(a.puts, 1); assert.doesNotMatch(c.text(), /Uploading/); c.unmount()
  })
}

for (const [name, open, n] of PAGES.slice(1)) test(`${name}: removed while the signer is asked, it isn't uploaded and doesn't come back`, async t => {
  const a = setup(t), c = await picked(a, open, n)
  await c.press("Remove"); await a.yes()
  assert.equal(a.puts, 0); assert.doesNotMatch(c.text(), /Uploading|didn't upload/)
  assert.ok(!c.root.all(x => x.localName === "img" && x.attributes.class === "song-art")[0])
  c.unmount()
})

test("profile: another link typed while the picture goes up stops it; Cancel works then too", async t => {
  const a = setup(t), c = await picked(a, PAGES[0][1], 0)
  assert.ok(!c.button("Cancel").disabled)
  const link = c.root.all(x => x.localName === "input" && x.attributes.placeholder === "https://…")[0] ?? c.root.all(x => x.localName === "input" && x.placeholder === "https://…")[0]
  await c.type(link, "https://mine.example/me.png"); await a.yes()
  assert.equal(a.puts, 0); assert.equal(link.value, "https://mine.example/me.png"); assert.doesNotMatch(c.text(), /Uploading/)
  c.unmount()
})

test("private bookmarks open once the signer is back, while the relays can't be reached", async () => {
  const sk = generateSecretKey(), pubkey = getPublicKey(sk), id = "e".repeat(64)
  const list = finalizeEvent({ kind: 10003, created_at: 5, tags: [["e", "f".repeat(64)]], content: "locked" }, sk)
  let away = true, asked = 0
  const decrypt = async () => { asked++; if (away) throw new Error("the signer didn't answer"); return JSON.stringify([["e", id]]) }
  const ctx = { session: { pubkey, method: "nip07" }, signer: { method: "nip07", crypto: { decrypt, decrypt04: decrypt } } }
  const offline = async () => ({ event: list, checked: false })
  await loadBookmarks(ctx, { latest: offline, retry: true })
  assert.match(bookmarksState().privateNote, /didn't answer/); assert.equal(asked, 1, "asked once, not twice")
  away = false
  // At once: not after the relays have been waited for.
  let relays
  const waiting = loadBookmarks(ctx, { latest: () => new Promise(r => { relays = r }), retry: true })
  await settle()
  assert.equal(bookmarksState().privateNote, ""); assert.equal(bookmarksState().privateSet.size, 1)
  relays({ event: list, checked: false }); await waiting
  assert.equal(bookmarksState().privateSet.size, 1); assert.equal(asked, 2)
})
