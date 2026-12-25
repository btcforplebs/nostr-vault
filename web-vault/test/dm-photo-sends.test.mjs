// Photos in private messages (web bug hunt 2026-12-22, #14, #44, #50 and the small ones): a photo's time is when it
// went, Try again keeps the reply, an empty video is refused, one that didn't load can be asked for again, and a file
// only the home network can open isn't sent. Throwaway keys; no relay or media server is reached.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { dmSendPlan, sendDmBatch } from "../src/net/dm-multi-send.js"
import { getMessages, resetMessages, sendMessage, unwrap } from "../src/net/dms.js"
import { encryptFile, fileMessage } from "../src/net/dm-file.js"
import { prepareVideo } from "../src/net/dm-video.js"
const { forOthers } = await import("../src/screens/compose/VaultMediaPicker.jsx")
const { DmPhoto } = await import("../src/components/DmPhoto.jsx")

const A = generateSecretKey(), B = generateSecretKey(), pk = getPublicKey, P = "ab".repeat(32)
const cryptoOf = sk => ({ encrypt: async (peer, x) => nip44.encrypt(x, nip44.getConversationKey(sk, peer)), decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)) })
const ctx = { vault: {}, session: { method: "nip07", pubkey: pk(A) }, signer: { signEvent: async x => finalizeEvent(x, A) }, account: { relays: { read: ["wss://r.example"], write: ["wss://w.example"] } } }
const enc = await encryptFile(new TextEncoder().encode("\xff\xd8 pic"))
const file = () => fileMessage("https://blossom.example/" + "c".repeat(64), enc, { mime: "image/jpeg" })
/** Sends with a relay that takes, or refuses, everything. -> { opts, theirs(): what the other person opened } */
function relay() {
  resetMessages(pk(A))
  const r = { up: true, sent: [] }
  r.opts = { crypto: cryptoOf(A), query: async () => [], chat: { query: async () => [], event: async () => ({ ok: true }) },
    publish: (_urls, ev) => { if (!r.up) return [Promise.reject(new Error("down"))]; r.sent.push(ev); return [Promise.resolve("ok")] } }
  r.theirs = async () => (await Promise.all(r.sent.filter(e => e.tags[0][1] === pk(B)).map(e => unwrap(e, cryptoOf(B), pk(B))))).sort((a, b) => a.at - b.at)
  return r
}
const failedOne = () => [...getMessages().messages.values()].find(m => m.failed)

test("a photo that took a while to go up is dated when it went, not when Send was pressed", async t => {
  const r = relay(), real = Date.now
  let skew = 0
  Date.now = () => real() + skew; t.after(() => { Date.now = real })
  const pressed = Math.floor(Date.now() / 1000)
  await sendMessage(ctx, pk(B), "", { ...r.opts, preview: "(photo)", prepare: async () => { skew = 90_000; return file() } })
  const [m] = await r.theirs()
  assert.ok(m.at >= pressed + 90, `dated ${m.at - pressed} s after Send`)
})

test("two photos that each take a while stay in order, never in the same second", async t => {
  const r = relay(), real = Date.now
  let skew = 0
  Date.now = () => real() + skew; t.after(() => { Date.now = real })
  await sendDmBatch(dmSendPlan("", [{ id: 1, file: {} }, { id: 2, file: {} }]), { lockFile: async () => { skew += 5000; return file() }, wait: async ms => { skew += ms }, send: (w, o) => sendMessage(ctx, pk(B), w, { ...r.opts, ...o }) })
  const [a, b] = await r.theirs()
  assert.ok(a.at < b.at)
})

test("Try again on a photo that answered a message still answers it", async () => {
  const r = relay(); r.up = false
  await assert.rejects(sendMessage(ctx, pk(B), "", { ...r.opts, preview: "(photo)", prepare: async () => file(), replyTo: P }))
  r.up = true
  await failedOne().resend()
  assert.equal((await r.theirs())[0].replyTo, P)
})

test("with words, the words carry the reply; the photo's Try again doesn't repeat it", async () => {
  const r = relay(), publish = r.opts.publish
  let n = 0
  r.opts.publish = (u, ev) => (ev.tags[0][1] === pk(B) && ++n > 1 && !r.again ? [Promise.reject(new Error("down"))] : publish(u, ev))
  await assert.rejects(sendMessage(ctx, pk(B), "look", { ...r.opts, preview: "look\n(photo)", prepare: async () => file(), replyTo: P }))
  r.again = true
  await failedOne().resend()
  const got = await r.theirs()
  assert.equal(got.length, 2)
  assert.equal(got.filter(m => m.replyTo === P).length, 1)
})

test("a video with nothing in it is refused", async () => {
  await assert.rejects(prepareVideo(new File([], "a.mp4", { type: "video/mp4" })), /Couldn't read that video/)
})

test("a file the Vault lists by its home-network link goes by a public server's copy, or not at all", () => {
  const sha = "d".repeat(64), home = `http://192.168.1.20/${sha}.jpg`
  const out = { sha256: sha, url: `https://media.example/${sha}.jpg`, servers: ["https://media.example"] }
  const both = { sha256: sha, url: home, servers: ["http://192.168.1.20", "https://media.example"] }, only = { sha256: sha, url: home, servers: ["http://192.168.1.20"] }
  assert.deepEqual(forOthers([out]), { ready: [out], home: [] })
  assert.equal(forOthers([both]).ready[0].url, `https://media.example/${sha}.jpg`)
  assert.deepEqual(forOthers([only]), { ready: [], home: [only] })
  assert.deepEqual(forOthers([{ ...only, url: "nonsense" }]).ready, [])
})

test("no home, mesh or Tor address, and no plain http, goes out with a Vault file", () => {
  const sha = "d".repeat(64), away = "https://media.example"
  for (const at of ["http://umbrel:3355", "https://umbrel", "http://npub1abc.fips", "https://npub1abc.fips", "https://abc.onion", "https://nas.home", "https://nas.fritz.box", "https://nas.localdomain", "https://nas.home.",
    "http://203.0.114.9:3355", "http://media.example", "https://192.168.1.20", "https://nas.local", "https://box.tail1.ts.net", "https://[fd00::1]", "https://me:pw@media.example"]) {
    const only = { sha256: sha, url: `${at}/${sha}.jpg`, servers: [at] }
    assert.deepEqual(forOthers([only]), { ready: [], home: [only] }, at)
    assert.equal(forOthers([{ ...only, servers: [at, away] }]).ready[0]?.url, `${away}/${sha}.jpg`, at)
  }
  const plain = { sha256: sha, url: "https://homes.example/a.jpg", servers: ["https://homes.example"] }
  assert.deepEqual(forOthers([plain]).ready, [plain])
})

test("a photo that couldn't load can be tried again", async () => {
  let asked = 0
  globalThis.fetch = async () => { asked++; throw new Error("offline") }
  const c = await draw(DmPhoto, { link: file().shown, load: true })
  await settle()
  const before = asked
  assert.ok(before > 0)
  await c.press("This photo couldn't load. Try again")
  assert.ok(asked > before)
  c.unmount()
})
