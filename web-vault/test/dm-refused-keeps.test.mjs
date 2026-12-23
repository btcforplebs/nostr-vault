// A private message that can't be sent at all keeps its text, photos and reply in the box (web bug hunt 2026-12-22,
// #18). The real conversation screen; no relay is reached and nothing is signed.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { roomKey, MAX_ROOM } from "../src/net/dm-room.js"
import { getMessages, sendMessage } from "../src/net/dms.js"
const { ConversationScreen } = await import("../src/screens/ConversationScreen.jsx")

const GIF = Buffer.from("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7", "base64")
URL.createObjectURL = () => "blob:local"; URL.revokeObjectURL = () => {}

function account(crypto) {
  const sk = generateSecretKey(), signed = []
  const route = { query: async () => [], event: async () => ({ ok: true, message: "" }), subscribe: () => () => {}, req: () => () => {} }
  return { signed, ctx: { session: { pubkey: getPublicKey(sk), method: "nip46" }, account: { follows: [], relays: { read: [], write: [], listed: [] } },
    signer: { method: "nip46", crypto, signEvent: async t => { signed.push(t); return finalizeEvent(t, sk) } }, vault: { outbox: route, inbox: route, feed: route, chat: route } } }
}
const seals = { encrypt: async () => "x", decrypt: async () => "x", encrypt04: async () => "x", decrypt04: async () => "x" }
const people = n => roomKey(Array.from({ length: n }, () => getPublicKey(generateSecretKey())))

test("a room over the limit: the refusal is said, and the text and photo stay in the box", async () => {
  const { ctx, signed } = account(seals), peer = people(MAX_ROOM + 1)
  const c = await draw(ConversationScreen, { ctx, peer })
  await c.type(c.first("textarea"), "a long message to everyone")
  await c.fire(c.first("form"), "drop", { dataTransfer: { files: [new File([GIF], "a.gif", { type: "image/gif" })] } })
  await settle()
  const photos = () => c.root.all(n => n.localName === "img" && (n.src ?? n.attributes.src) === "blob:local").length
  assert.equal(photos(), 1, "the photo is in the tray")
  await c.fire(c.first("form"), "submit")
  assert.match(c.text(), /more than 25 people, so it can't be answered here/)
  assert.equal(c.first("textarea").value, "a long message to everyone")
  assert.equal(photos(), 1)
  assert.deepEqual(signed, [])
  assert.equal([...getMessages().messages?.values?.() ?? []].length, 0)
  await assert.rejects(sendMessage(ctx, peer, "x"), /more than 25 people/, "the send itself still refuses")
  c.unmount()
})
