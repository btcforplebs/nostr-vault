// Web twin of Android #3354 / Apple DMMediaSender: the DM + menu (several photos and videos, From your Vault, Paste
// Photo; net/dm-multi-send.js) and who reacted in a DM (GroupReactorsSheet.jsx, as Apple and Android #3331).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { dmSendPlan, sendDmBatch } from "../src/net/dm-multi-send.js"
import { unwrap, sendMessage, resetMessages } from "../src/net/dms.js"
import { encryptFile, fileMessage } from "../src/net/dm-file.js"

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")
const photo = { id: 1, file: { name: "a.jpg" }, video: false }
const video = { id: 2, file: { name: "b.mp4" }, video: true }
const vault = { id: 3, hosted: { url: "https://media.example/" + "d".repeat(64) + ".jpg" }, video: false }

test("dmSendPlan: the words first, then the tray in pick order; a Vault item goes as its link", () => {
  assert.deepEqual(dmSendPlan("hi", [photo, vault, video]).map(s => s.kind), ["text", "file", "link", "file"])
  assert.equal(dmSendPlan("", [vault])[0].url, vault.hosted.url)
  assert.deepEqual(dmSendPlan("", []), [])
  assert.deepEqual(dmSendPlan("just words", []), [{ kind: "text", text: "just words" }])
  assert.deepEqual(dmSendPlan("", [{ id: 9 }]), [], "an item with neither a file nor a link sends nothing")
})

test("sendDmBatch: one message each, a second apart, the reply on the first only; a failure doesn't stop the rest", async () => {
  let t = 10_400 // ms
  const waits = [], calls = []
  const send = async (text, opts) => { calls.push({ text, opts, at: Math.floor(t / 1000) }); if (text === "boom") throw new Error("refused"); t += 100 }
  const lockFile = async item => ({ locked: item.id })
  const failed = await sendDmBatch([{ kind: "text", text: "boom" }, ...dmSendPlan("", [photo, vault, video])], {
    send, lockFile, replyTo: "r1", clock: () => t, wait: async ms => { waits.push(ms); t += ms } })
  assert.equal(failed.length, 1); assert.equal(failed[0].message, "refused")
  assert.equal(calls.length, 4)
  assert.deepEqual(calls.map(c => c.at), [10, 11, 12, 13], "each in its own second, in order")
  assert.equal(calls[0].opts.replyTo, "r1")
  assert.ok(calls.slice(1).every(c => !("replyTo" in c.opts)), "only the first carries the reply")
  assert.equal(calls[1].opts.preview, "(photo)"); assert.equal(calls[3].opts.preview, "(video)")
  assert.deepEqual(await calls[1].opts.prepare(), { locked: 1 })
  assert.equal(calls[2].text, vault.hosted.url); assert.equal(calls[2].opts.prepare, undefined, "a Vault link uploads nothing")
  assert.ok(waits.every(ms => ms > 0 && ms <= 1000))
})

test("sendDmBatch: a timer that wakes early (CI saw it) is waited out again, so no two share a second", async () => {
  let t = 10_700 // ms
  const at = [], waits = []
  const send = async () => { at.push(Math.floor(t / 1000)); t += 5 }
  // Each wait comes back 1 ms short of the second it was asked for, as a timer can by the wall clock.
  const wait = async ms => { waits.push(ms); t += Math.max(1, ms - 1) }
  await sendDmBatch(dmSendPlan("a", [vault, vault]), { send, lockFile: async () => ({}), clock: () => t, wait })
  assert.deepEqual(at, [10, 11, 12], "each in a second of its own")
  assert.ok(waits.length > 2, "the short waits were topped up")
  assert.ok(waits.every(ms => ms > 0))
})

test("through dms.js sendMessage: words (kind 14), a locked photo (kind 15), a Vault link (kind 14), sorted in order", async () => {
  const A = generateSecretKey(), B = generateSecretKey(), pk = sk => getPublicKey(sk)
  const cryptoOf = sk => ({
    encrypt: async (peer, x) => nip44.encrypt(x, nip44.getConversationKey(sk, peer)),
    decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
  })
  const ctx = { vault: {}, session: { method: "nip07", pubkey: pk(A) }, signer: { signEvent: async x => finalizeEvent(x, A) }, account: { relays: { read: ["wss://r.example"], write: ["wss://w.example"] } } }
  resetMessages(pk(A))
  const sent = []
  const publish = (urls, ev) => { sent.push(ev); return [Promise.resolve("ok")] }
  const opts = { crypto: cryptoOf(A), query: async () => [], chat: { query: async () => [], event: async () => ({ ok: true }) }, publish }
  const P = "ab".repeat(32)
  const enc = await encryptFile(new TextEncoder().encode("\xff\xd8 pic"))
  const lockFile = async () => fileMessage("https://blossom.example/" + "c".repeat(64), enc, { mime: "image/jpeg" })
  const failed = await sendDmBatch(dmSendPlan("look", [photo, vault]), { replyTo: P, lockFile, send: (w, o) => sendMessage(ctx, pk(B), w, { ...opts, ...o }) })
  assert.deepEqual(failed, [])
  const theirs = []
  for (const ev of sent.filter(e => e.tags[0][1] === pk(B))) theirs.push(await unwrap(ev, cryptoOf(B), pk(B)))
  theirs.sort((a, b) => a.at - b.at)
  assert.equal(theirs.length, 3)
  assert.equal(theirs[0].content, "look"); assert.equal(theirs[0].replyTo, P)
  assert.match(theirs[1].content, /blossom\.example/); assert.equal("replyTo" in theirs[1], false)
  assert.equal(theirs[2].content, vault.hosted.url); assert.equal("replyTo" in theirs[2], false)
  assert.ok(theirs[0].at < theirs[1].at && theirs[1].at < theirs[2].at, "strictly in order")
})

test("the DM screen uses the group's + menu, tray, Vault sheet and who-reacted sheet", () => {
  const conv = src("screens/ConversationScreen.jsx")
  for (const part of ["<GroupAttachButton", "<GroupAttachTray", "<GroupVaultPicker", "useGroupTray(draft", "useReactorTaps(thread", "<GroupReactorsSheet"]) assert.ok(conv.includes(part), part)
  assert.doesNotMatch(conv, /dm-photo-button/, "the single Photo button is gone")
  // A chip tap names the bubble's data-id (the wrap id); the chips are keyed on the rumor id.
  assert.match(conv, /chipsOf\(rows\.find\(m => m\.id === reactorsOf\)\?\.rid\)/)
  assert.match(conv, /sendDmBatch\(dmSendPlan\(t, items\)/)
})

test("the + menu says what Apple and Android say", () => {
  const menu = src("components/GroupAttach.jsx")
  assert.match(menu, />Photos &amp; videos</); assert.match(menu, />From your Vault</); assert.match(menu, />Paste Photo</)
})

test("Reels: the scope button says Classic vines, as on Apple", async () => {
  const { REEL_SCOPES } = await import("../src/readers/reels.js")
  assert.equal(REEL_SCOPES.find(s => s.id === "classic").label, "Classic vines")
})
