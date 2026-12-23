// The song changes while a comment is being written or a split zap is open (web bug hunt 2026-12-22, #10): both stay
// with the song they were opened on. The real Now Playing, with a pretend wallet and relays (support/wallet.mjs).
import { paid, walletUri } from "./support/wallet.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { setActionContext } from "../src/net/actions.js"
import { putProfile } from "../src/net/profiles.js"
import { connectWallet, ensureWallet, loadWallet } from "../src/net/wallet.js"
const { NowPlaying } = await import("../src/readers/NowPlaying.jsx")
const { AudioComments } = await import("../src/readers/AudioComments.jsx")
const { playerTarget } = await import("../src/readers/audio-comments.js")

const sk = generateSecretKey(), me = getPublicKey(sk), signed = []
const none = { query: async () => [], event: async () => ({ ok: true, message: "" }) }
setActionContext({ session: { pubkey: me, method: "nip07" }, signer: { method: "nip07", signEvent: async t => { signed.push(t); return finalizeEvent(t, sk) } },
  vault: { outbox: none, feed: none }, account: { follows: [], relays: { read: ["wss://relay.example"], write: ["wss://relay.example"] } } })
ensureWallet(me); await settle(1)
let record = null
await loadWallet(me, { get: async () => record, put: async v => { record = v } })
await connectWallet(walletUri)

const payee = name => {
  const key = generateSecretKey()
  putProfile(finalizeEvent({ kind: 0, created_at: 1_700_000_000, tags: [], content: JSON.stringify({ name, lud16: `${name}@zaps.example` }) }, key))
  return { pubkey: getPublicKey(key), relay: null, weight: 1 }
}
const track = (title, ...names) => {
  const splits = names.map(payee), author = splits[0].pubkey
  return { id: title, title, artist: `${title} band`, duration: 100, author, splits, source: { kind: "nostrTrack", id: `36787:${author}:${title}` } }
}
const state = t => ({ queue: [t], index: 0, track: t, time: 0, duration: 100, playing: true, repeat: "off", rate: 1, shuffled: false })
const one = track("One", "ann", "bob"), two = track("Two", "cat", "dan")

test("a comment started on one song is kept, and sent, for that song when the next one starts", async () => {
  const c = await draw(NowPlaying, { state: state(one), onClose() {} })
  await c.press("Comments")
  await c.type(c.first("textarea"), "love this one")
  await c.again({ state: state(two), onClose() {} })
  assert.match(c.text(), /TwoTwo band/, "the next song plays")
  assert.equal(c.first("textarea").value, "love this one", "the draft is still there")
  assert.match(c.text(), /On “One”, which isn't playing now/)
  signed.length = 0
  await c.press("Send")
  assert.equal(signed.length, 1)
  assert.equal(signed[0].content, "love this one")
  assert.ok(JSON.stringify(signed[0].tags).includes(one.source.id))
  assert.ok(!JSON.stringify(signed[0].tags).includes(two.source.id))
  // Closed and opened again: the song playing now, with an empty box.
  await c.press("Comments"); await c.press("Comments")
  assert.equal(c.first("textarea").value, "")
  assert.doesNotMatch(c.text(), /isn't playing now/)
  c.unmount()
})

test("a like and a draft don't carry over when the comments are for another song", async () => {
  const c = await draw(AudioComments, { target: playerTarget(one) })
  await c.type(c.first("textarea"), "half a thought")
  await c.press(/^♡/)
  assert.ok(c.button(/^♥/))
  await c.again({ target: playerTarget(two) })
  assert.ok(c.button(/^♡/), "not liked")
  assert.equal(c.first("textarea").value, "")
  c.unmount()
})

test("a split zap open when the song changes still pays the people of the song it was opened on", async () => {
  const c = await draw(NowPlaying, { state: state(one), onClose() {} })
  await c.press(/^\s*Zap/)
  assert.match(c.text(), /Split between 2/)
  await c.again({ state: state(two), onClose() {} })
  assert.match(c.text(), /For “One”, which isn't playing now/)
  assert.match(c.text(), /ann.*bob/); assert.doesNotMatch(c.text(), /cat/)
  signed.length = 0
  await c.fire(c.root.all(n => n.localName === "button" && n.attributes.class === "primary")[0], "click"); await settle(20)
  assert.deepEqual(paid.map(p => p[0]), ["ann", "bob"])
  assert.ok(signed.every(t => t.tags.some(x => x[0] === "a" && x[1] === one.source.id)), "and names that song")
  await c.press("Close")
  await c.press(/^\s*Zap/)
  assert.match(c.text(), /cat.*dan/, "opened again: the song playing now")
  c.unmount()
})
