// Being offline doesn't mark emoji links dead, and the page recovers once the connection is back (parity review
// 2026-12-27, Web 4; iPhone and Mac #4266). The real Emoji page on fake images and relays. Throwaway keys.
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"

const heard = new Map()
globalThis.addEventListener = (t, f) => heard.set(t, [...(heard.get(t) ?? []), f])
globalThis.removeEventListener = (t, f) => heard.set(t, (heard.get(t) ?? []).filter(x => x !== f))
globalThis.location ??= { hash: "#/vault/emoji", hostname: "nostrvault.app" }
let online = true, image = null
Object.defineProperty(globalThis.navigator, "onLine", { get: () => online, configurable: true })
const go = on => { online = on; for (const f of heard.get(on ? "online" : "offline") ?? []) f() }
const asked = []
// An image loads when `image(url)` says so; offline none does.
globalThis.Image = class { set src(u) { asked.push(u); setTimeout(() => { if (online && image(u)) { this.naturalWidth = 8; this.onload?.() } else this.onerror?.() }, 5) } }
globalThis.fetch = async () => { throw new TypeError("Failed to fetch") }

const { checkLinks } = await import("../src/net/emoji-links.js")
const { EmojiScreen } = await import("../src/screens/emoji/EmojiScreen.jsx")

test("a link that fails offline, or while the connection drops, has no state; online it is dead", async () => {
  const urls = ["https://x.example/a.png", "https://x.example/b.png"], check = opts => checkLinks(urls, { parallel: 1, ...opts })
  assert.equal((await check({ online: () => false, probe: () => assert.fail("nothing to try") })).size, 0)
  let on = true
  const lost = await check({ online: () => on, probe: async u => { if (u === urls[0]) return true; on = false; return false } })
  assert.deepEqual([...lost], [[urls[0], "ok"]], "what loaded before is kept")
  const blip = await check({ probe: async () => { go(false); go(true); return false } })
  assert.equal(blip.size, 0, "back by the time it's judged, still not checked")
  assert.deepEqual([...(await check({ probe: async () => false })).values()], ["dead", "dead"])
})

const sk = generateSecretKey(), me = getPublicKey(sk), set = `30030:${me}:cats`
const cats = finalizeEvent({ kind: 30030, created_at: 1_700_000_000, content: "", tags: [["d", "cats"], ["title", "Cats"], ["emoji", "purr", "https://img.example/purr.png"], ["emoji", "gone", "https://img.example/gone.png"]] }, sk)
const list = finalizeEvent({ kind: 10030, created_at: 1_700_000_000, content: "", tags: [["a", set]] }, sk)
let kept = [] // this browser's vault
const read = f => [list, cats].filter(e => f.kinds?.includes(e.kind))
pool.querySync = async (_r, f) => (online ? read(f) : [])
pool.subscribeEose = (urls, f, p) => { setTimeout(() => { if (online) for (const e of read(f)) p.onevent?.(e); p.onclose?.(urls.map(url => ({ url, reason: online ? "closed automatically on eose" : "connection failed" }))) }); return { close() {} } }
pool.ensureRelay = async () => { throw new Error("no network in tests") }
const store = { query: async f => kept.filter(e => f.kinds?.includes(e.kind)), event: async () => ({ ok: true }) }
const ctx = { session: { pubkey: me }, account: { follows: [], relays: { read: ["wss://r.example"], write: ["wss://r.example"] } }, signer: { readOnly: true }, vault: { outbox: store, feed: store, inbox: store } }
const until = async (what, why, c) => { for (let i = 0; i < 40; i++) { if (what()) return; await settle(2) } assert.fail(`${why}: ${c.text().slice(0, 500)}`) }
const image404 = u => !u.includes("gone")

test("opened offline: no dead links; back online the images load again and only the dead one is dead", async () => {
  kept = [list, cats]; image = image404; go(false)
  const c = await draw(EmojiScreen, { ctx })
  await until(() => /Cats/.test(c.text()), "the set isn't there", c)
  await settle(5)
  assert.doesNotMatch(c.text(), /Dead links/)
  const img = () => c.root.all(n => n.localName === "img" && n.attributes.src?.includes("purr"))[0], before = img()
  go(true)
  await until(() => /Dead links \(1\)/.test(c.text()), "never checked again", c)
  assert.match(c.text(), /:gone:/); assert.notEqual(img(), before, "the image that failed is asked for again")
  // Its server is back: the next time the connection returns it isn't dead any more.
  image = () => true; asked.length = 0
  go(false); go(true)
  await until(() => !/Dead links/.test(c.text()), "still dead", c)
  assert.deepEqual([...new Set(asked)], ["https://img.example/gone.png"], "links that loaded aren't checked twice")
  c.unmount()
})

test("a set read before stays when the connection comes back and no relay answers", async () => {
  kept = [list]; image = () => true; go(true)
  const c = await draw(EmojiScreen, { ctx })
  await until(() => /Cats/.test(c.text()), "the set isn't there", c)
  pool.querySync = async () => []
  pool.subscribeEose = (urls, f, p) => { setTimeout(() => p.onclose?.(urls.map(url => ({ url, reason: "connection failed" })))); return { close() {} } }
  go(false); go(true)
  await settle(10)
  assert.match(c.text(), /Cats/); assert.match(c.text(), /purr/)
  c.unmount()
})
