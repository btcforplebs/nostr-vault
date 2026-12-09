// W-O5 (outbox model): a message goes to at most 3 relays of the one list picked for each side (10050, else 10002
// read, else your write relays), as iPhone/Mac and Android do. Throwaway keys, stubbed relays: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { DM_SEND_RELAYS, dmSendRelays, resetMessages, sendMessage } from "../src/net/dms.js"

const A = generateSecretKey(), B = generateSecretKey()
const pk = sk => getPublicKey(sk)
const cryptoOf = sk => ({
  encrypt: async (peer, t) => nip44.encrypt(t, nip44.getConversationKey(sk, peer)),
  decrypt: async (peer, c) => nip44.decrypt(c, nip44.getConversationKey(sk, peer)),
})
const chat = () => ({ query: async () => [], event: async () => ({ ok: true, message: "" }) })
const ctxOf = (sk, write) => ({ vault: {}, session: { method: "nip07", pubkey: pk(sk) }, signer: { signEvent: async t => finalizeEvent(t, sk) }, account: { relays: { read: write, write } } })
const many = (who, n) => Array.from({ length: n }, (_, i) => `wss://${who}${i}.example`)

test("the cap: 3 network relays in the list's order, once each; a loopback only on your own copy, uncounted", () => {
  assert.equal(DM_SEND_RELAYS, 3)
  assert.deepEqual(dmSendRelays(["wss://a.example/", "wss://a.example", ...many("x", 5)]), ["wss://a.example", "wss://x0.example", "wss://x1.example"])
  assert.deepEqual(dmSendRelays(["ws://127.0.0.1:4869", ...many("x", 4)]), many("x", 3))
  assert.deepEqual(dmSendRelays(["ws://127.0.0.1:4869", ...many("x", 4)], { keepLocal: true }), [...many("x", 3), "ws://127.0.0.1:4869"])
  assert.deepEqual(dmSendRelays(undefined), [])
  // Their copy goes only to public relays: their list can't point this browser at the LAN, CGNAT or the mesh.
  const hostile = ["ws://192.168.1.5", "wss://nas.local", "wss://node.fips", "wss://100.80.1.1", "wss://box.ts.net", "wss://localhost."]
  assert.deepEqual(dmSendRelays([...hostile, "wss://inbox.example"]), ["wss://inbox.example"])
  assert.deepEqual(dmSendRelays(hostile), [])
  // Your own copy keeps what your own list names (a LAN vault), loopback uncounted.
  assert.deepEqual(dmSendRelays(["ws://192.168.1.5", "ws://127.0.0.1:4869"], { keepLocal: true }), ["ws://192.168.1.5", "ws://127.0.0.1:4869"])
})

test("a send reaches 3 of their 10050 and 3 of your own, never more", async () => {
  const theirs = finalizeEvent({ kind: 10050, created_at: 2, content: "", tags: many("b", 6).map(u => ["relay", u]) }, B)
  const mine = finalizeEvent({ kind: 10050, created_at: 2, content: "", tags: many("a", 5).map(u => ["relay", u]) }, A)
  const query = async (relays, f) => (f.authors[0] === pk(B) ? [theirs] : [mine])
  const sent = []
  const publish = (urls, ev) => { sent.push({ url: urls[0], to: ev.tags.find(t => t[0] === "p")[1] }); return [Promise.resolve("ok")] }
  resetMessages(pk(A))
  globalThis.localStorage = { getItem: () => null }
  try {
    await sendMessage(ctxOf(A, ["wss://w.example"]), pk(B), "hi", { crypto: cryptoOf(A), query, chat: chat(), publish })
  } finally { delete globalThis.localStorage }
  await new Promise(r => setTimeout(r, 20)) // the self-copy goes out once theirs was taken
  assert.deepEqual(sent.filter(s => s.to === pk(B)).map(s => s.url), many("b", 3))
  assert.deepEqual(sent.filter(s => s.to === pk(A)).map(s => s.url), many("a", 3))
})

test("no 10050 and no 10002: 3 of your write relays, the last resort, so a send never refuses", async () => {
  const sent = []
  const publish = (urls, ev) => { sent.push({ url: urls[0], to: ev.tags.find(t => t[0] === "p")[1] }); return [Promise.resolve("ok")] }
  resetMessages(pk(A))
  await sendMessage(ctxOf(A, many("w", 5)), pk(B), "hi", { crypto: cryptoOf(A), query: async () => [], chat: chat(), publish })
  assert.deepEqual(sent.filter(s => s.to === pk(B)).map(s => s.url), many("w", 3))
})
