// Trying again after "no relay took it" sends the same signed post: a relay may have had the first one without
// answering, and a second one would show twice (parity review 2026-12-27, Web 5). Un-delete, a song and an episode,
// the real screens. Throwaway keys and a stubbed pool: nothing is published.
import { draw, settle } from "./support/screen.mjs"
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { undelete } from "../src/net/recently-deleted.js"
import { keep } from "../src/screens/podcasts/kept-form.js"
globalThis.addEventListener ??= () => {}; globalThis.removeEventListener ??= () => {}
globalThis.location ??= { hash: "#/song", href: "https://nostrvault.app/#/song", hostname: "nostrvault.app" }
globalThis.history ??= { state: null, back() {}, replaceState() {}, pushState() {} }
const { SongPublishScreen } = await import("../src/screens/song/SongPublishScreen.jsx")
const { PodcastEpisodeScreen } = await import("../src/screens/podcasts/PodcastEpisodeScreen.jsx")

let sent = [], takes = false, clock = 1_800_000_000
pool.publish = (urls, ev) => { sent.push(ev); const ok = takes; return urls.map(() => ok ? Promise.resolve("") : Promise.reject(new Error("timed out"))) }
pool.querySync = async () => []
Date.now = () => clock * 1000
beforeEach(() => { sent = []; takes = false })

function account() {
  const sk = generateSecretKey(), me = getPublicKey(sk), none = { query: async () => [], event: async () => ({ ok: true }) }
  const c = { me, signed: 0, ctx: { session: { pubkey: me }, account: { follows: [], relays: { read: [], write: ["wss://w.example"] } }, vault: { outbox: none, feed: none },
    signer: { method: "nip07", signEvent: async t => { c.signed++; return finalizeEvent(t, sk) } } } }
  return c
}
const audio = (n = 1) => ({ state: "done", name: "a.mp3", audio: { urls: [`https://cdn.example/${n}.mp3`], mime: "audio/mpeg", sha256: String(n).repeat(64), size: 9, duration: 60 } })
const tag = (ev, name) => ev.tags.find(t => t[0] === name)?.[1]

test("Un-delete tried again sends the post it signed, not a second one", async () => {
  const { ctx, me } = account(), gone = []
  const post = { id: "a".repeat(64), pubkey: me, kind: 1, content: "hello", tags: [["t", "x"]] }
  const store = { remove: async id => { gone.push(id) } }
  await assert.rejects(undelete(ctx, post, { store }), /No relay took it/)
  assert.deepEqual(gone, [])
  clock += 60; takes = true
  const out = await undelete(ctx, post, { store })
  assert.equal(sent.length, 2)
  assert.equal(sent[1].id, sent[0].id); assert.equal(out.id, sent[0].id); assert.deepEqual(gone, [post.id])
  // Another post is its own.
  await undelete(ctx, { ...post, id: "b".repeat(64), content: "other" }, { store })
  assert.notEqual(sent[2].id, sent[0].id)
})

const show = finalizeEvent({ kind: 10154, created_at: 1, content: "", tags: [["title", "Sand Talk"]] }, generateSecretKey())
const FORMS = [
  ["song", "song", "Publish song", ctx => draw(SongPublishScreen, { ctx }), ev => tag(ev, "d")],
  ["episode", "episode", "Publish episode", ctx => draw(PodcastEpisodeScreen, { ctx, find: async () => ({ show, list: null, slot: "taken", listKnown: true }) }), ev => tag(ev, "i")],
]
for (const [name, form, button, open, idOf] of FORMS) {
  const field = (c, n) => c.root.all(x => x.attributes.name === n)[0]
  const submit = async c => { await c.fire(c.root.all(x => x.localName === "form")[0], "submit"); await settle(6) }
  const start = async (a, file = audio()) => {
    keep(`${a.me}:${form}`, "audio", file)
    const c = await open(a.ctx); await settle(3)
    await c.type(field(c, "title"), "First light")
    return c
  }
  test(`${name}: published again after no relay took it is the same signed one, asked of the signer once`, async () => {
    const a = account(), c = await start(a)
    await submit(c)
    assert.match(c.text(), /No relay took it/); assert.ok(c.text().includes(button))
    clock += 60; takes = true
    await submit(c)
    assert.match(c.text(), /is out\./)
    assert.equal(sent.length, 2); assert.equal(sent[1].id, sent[0].id); assert.equal(a.signed, 1)
    c.unmount()
    const d = await start(a)
    await submit(d)
    assert.notEqual(idOf(sent[2]), idOf(sent[0]), "the next one is a new one")
    d.unmount()
  })
  test(`${name}: edited before the next try, it's signed again as the same ${name}; another audio file is another one`, async () => {
    const a = account(), c = await start(a)
    await submit(c)
    clock += 60
    await c.type(field(c, "title"), "First light, mastered")
    await submit(c)
    assert.notEqual(sent[1].id, sent[0].id); assert.equal(tag(sent[1], "title"), "First light, mastered")
    assert.equal(idOf(sent[1]), idOf(sent[0])); assert.ok(sent[1].created_at > sent[0].created_at, "the newer one replaces it")
    c.unmount()
    const d = await start(a, audio(2))
    await submit(d)
    assert.notEqual(idOf(sent[2]), idOf(sent[0]))
    d.unmount()
  })
}

test("a signer that says no leaves nothing to send again", async () => {
  const a = account(), c = await (keep(`${a.me}:song`, "audio", audio()), draw(SongPublishScreen, { ctx: a.ctx }))
  await c.type(c.root.all(x => x.attributes.name === "title")[0], "Quiet")
  const sign = a.ctx.signer.signEvent
  a.ctx.signer.signEvent = async () => { throw new Error("declined") }
  await c.fire(c.root.all(x => x.localName === "form")[0], "submit"); await settle(6)
  assert.match(c.text(), /declined/); assert.equal(sent.length, 0)
  a.ctx.signer.signEvent = sign; takes = true
  await c.fire(c.root.all(x => x.localName === "form")[0], "submit"); await settle(6)
  assert.equal(sent.length, 1); assert.match(c.text(), /is out\./)
  c.unmount()
})
