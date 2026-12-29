// Live, Articles, Music and the picture searches keep working after a failure, and one odd event can't take a page
// down: the real screens, throwaway keys, no network.
import { registerHooks } from "node:module"
import "./support/no-network.mjs"
import { draw, settle, Node } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { h } from "preact"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"

// The meme picture itself is drawn on a canvas, which node hasn't got: a stand-in whose export waits to be let go.
globalThis.memeStub = { made: [] }
registerHooks({ load(url, context, next) {
  if (url.endsWith("/meme-render.js")) return { format: "module", shortCircuit: true, source: `
    export const loadPicture = async () => ({ width: 10, height: 10, frames: [{ delay: 1 }], animated: false }), loadFont = async () => {}
    export const drawCaption = () => 10, drawFrame = () => {}, exportGif = async () => null
    export const exportPng = () => new Promise(r => globalThis.memeStub.made.push(r))` }
  return next(url, context)
} })
Node.prototype.getContext = () => ({ clearRect() {} })

const sk = generateSecretKey(), me = getPublicKey(sk), hostSk = generateSecretKey(), host = getPublicKey(hostSk)
const signed = (t, by = hostSk) => finalizeEvent({ content: "", tags: [], created_at: 1_700_000_000, ...t }, by)
let sign = async t => finalizeEvent(t, sk)
const none = { query: async () => [], event: async () => ({ ok: true }) }
const ctx = { session: { pubkey: me, method: "nip07" }, signer: { method: "nip07", crypto: null, signEvent: t => sign(t) }, vault: { outbox: none, inbox: none, feed: none },
  account: { loaded: true, follows: [host], relays: { read: [], write: [], listed: [] } } }
const stream = { address: `30311:${host}:show`, author: host, host, identifier: "show", chatRelays: ["wss://chat.example"], title: "Show", previews: [] }
let published = []
pool.querySync = async () => []
pool.subscribeMany = () => ({ close() {} })
pool.publish = (relays, ev) => { published.push(ev); return [Promise.resolve("")] }
const offline = yes => Object.defineProperty(globalThis, "navigator", { configurable: true, value: { onLine: !yes, userAgent: "node" } })

const { LiveChat, ChatRow, useLiveChat } = await import("../src/readers/LiveChat.jsx")
// The stream's page and its full-screen copy, each with its own box, as LiveScreen.jsx draws them.
const Page = ({ full }) => { const chat = useLiveChat(ctx, stream); return full ? h("main", null, h(LiveChat, { ctx, stream, chat, overlay: true })) : h(LiveChat, { ctx, stream, chat }) }
const box = c => c.root.all(n => n.localName === "input" && n.attributes.class === "live-input" || n.className === "live-input")[0]
const enter = c => c.fire(box(c), "keydown", { key: "Enter" })

test("live chat: what's typed is still there on going full screen", async () => {
  const c = await draw(Page, { full: false })
  await c.type(box(c), "half a line"); await c.again({ full: true })
  assert.equal(box(c).value, "half a line"); c.unmount()
})

test("live chat: Return twice sends once, and the next line typed meanwhile stays", async () => {
  published = []
  const held = []
  sign = t => new Promise(r => held.push(() => r(finalizeEvent(t, sk))))
  const c = await draw(Page, { full: false })
  await c.type(box(c), "hello"); await enter(c); await enter(c)
  assert.equal(held.length, 1)
  await c.type(box(c), "and more"); await enter(c)
  assert.equal(held.length, 1, "one at a time")
  held[0](); await settle()
  assert.deepEqual(published.map(e => e.content), ["hello"]); assert.equal(box(c).value, "and more")
  c.unmount()
})

test("live chat: a line that fails comes back, ahead of what was typed since", async () => {
  let refuse
  sign = () => new Promise((_, no) => { refuse = () => no(new Error("Not signed")) })
  const c = await draw(Page, { full: false })
  await c.type(box(c), "hello"); await enter(c); await c.type(box(c), "again"); refuse(); await settle()
  assert.equal(box(c).value, "hello again"); assert.match(c.text(), /Not signed/)
  c.unmount(); sign = async t => finalizeEvent(t, sk)
})

test("live chat: a message dated past any calendar is a row like the rest", async () => {
  const { chatRows } = await import("../src/readers/live-chat.js")
  const rows = chatRows([signed({ kind: 1311, content: "hi", created_at: 9_000_000_000_000, tags: [["a", stream.address]] })], stream.address)
  assert.equal(rows.length, 1)
  const c = await draw(ChatRow, { ctx, row: rows[0] }); assert.match(c.text(), /hi/); c.unmount()
})

test("an article whose published date is past any calendar shows the day it was signed", async () => {
  const { displayDate } = await import("../src/readers/longform.js")
  const ev = at => signed({ kind: 30023, content: "body", tags: [["d", "a"], ["title", "T"], ["published_at", at]] })
  for (const at of ["1700000000000000", "99999999999999999999"]) assert.equal(displayDate(ev(at)), 1_700_000_000)
  assert.equal(displayDate(ev("1600000000")), 1_600_000_000)
  assert.ok(new Date(displayDate(signed({ kind: 30023, created_at: 9_000_000_000_000 })) * 1000).toISOString())
})

test("an id too long for an address gives no address, not a wrong one or an error", async () => {
  const { streamLink } = await import("../src/readers/live.js"), { streamNaddr, streamShareLink } = await import("../src/readers/live-chat.js")
  const { longFormLink } = await import("../src/readers/longform.js"), { songNaddr } = await import("../src/readers/song-share.js")
  for (const d of ["x".repeat(300), "é".repeat(200), "x".repeat(6000)]) {
    const long = { ...stream, identifier: d }
    assert.equal(streamLink(long), "https://zap.stream/"); assert.equal(streamNaddr(long), null); assert.match(streamShareLink(long), /\/p\/npub1/)
    assert.equal(longFormLink(signed({ kind: 30023, tags: [["d", d], ["t", "zapcooking"]] })), null)
    assert.equal(songNaddr(`31337:${host}:${d}`), null)
  }
  assert.match(streamLink(stream), /naddr1/)
})

for (const [name, file, words] of [["Live", "LiveScreen", /Offline: Live needs the network/], ["Marketplace", "MarketplaceScreen", /Offline: the Marketplace needs the network/]])
  test(`${name} opened offline says so, not a page still loading`, async () => {
    const Screen = (await import(`../src/readers/${file}.jsx`))[file]
    offline(true)
    try { const c = await draw(Screen, { ctx }); assert.match(c.text(), words); c.unmount() } finally { offline(false) }
  })

test("a music search that failed stops saying so once one works, or the box is empty", async () => {
  const { MusicScreen } = await import("../src/readers/MusicScreen.jsx")
  const real = globalThis.fetch
  let down = true
  globalThis.fetch = async url => { if (down && /search/.test(url)) throw new Error("no route"); return { ok: true, status: 200, json: async () => [] } }
  try {
    const c = await draw(MusicScreen, { ctx }), field = c.root.all(n => n.localName === "input")[0]
    const search = async q => { await c.type(field, q); await settle(12) }
    await search("one"); assert.match(c.text(), /Search failed/)
    down = false; await search("two"); assert.doesNotMatch(c.text(), /Search failed/)
    down = true; await search("three"); assert.match(c.text(), /Search failed/)
    await search(""); assert.doesNotMatch(c.text(), /Search failed/)
    c.unmount()
  } finally { globalThis.fetch = real }
})

test("GIFs: Try Again asks again for what failed, not for the search before it", async () => {
  const { GifGrid } = await import("../src/screens/compose/meme/GifGrid.jsx")
  const real = globalThis.fetch, asked = []
  let down = false
  globalThis.fetch = async url => { asked.push(new URL(url).search); if (down) throw new Error("no route"); return { ok: true, status: 200, json: async () => ({ gifs: [] }) } }
  try {
    const c = await draw(GifGrid, { onPick() {} }), go = async q => { await c.type(c.first("input"), q); await c.fire(c.first("form"), "submit") }
    await go("cats"); down = true; await go("dogs")
    await c.press("Try Again")
    assert.match(asked.at(-1), /dogs/); c.unmount()
  } finally { globalThis.fetch = real }
})

test("a meme with captions asks before it's thrown away, and one left while being made isn't attached", async () => {
  const { MemeSheet } = await import("../src/screens/compose/meme/MemeSheet.jsx")
  const real = globalThis.fetch, asked = [], attached = []
  let leave = false
  globalThis.confirm = q => { asked.push(q); return leave }
  globalThis.fetch = async () => ({ ok: true, status: 200, json: async () => ({ success: true, data: { memes: [{ id: "1", name: "Two Buttons", url: "https://i.imgflip.com/1.jpg", width: 600, height: 900, box_count: 2 }] } }) })
  try {
    const c = await draw(MemeSheet, { onAttach: f => attached.push(f), onClose() {} }); await settle()
    const pick = () => c.fire(c.root.all(n => n.localName === "button" && /Two Buttons/.test(n.textContent))[0], "click")
    const back = () => c.press(/Back/), field = () => c.first("textarea") ?? c.first("input")
    await pick(); await back(); assert.equal(asked.length, 0, "nothing written, nothing to ask")
    await pick(); await c.type(field(), "me"); await back()
    assert.equal(asked.length, 1); assert.equal(field()?.value, "me", "still in the editor")
    await c.press(/Attach/); leave = true; await back()
    memeStub.made.shift()("file"); await settle()
    assert.deepEqual(attached, []); c.unmount()
  } finally { globalThis.fetch = real; delete globalThis.confirm }
})
