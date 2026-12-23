// Cancel on "Still trying your signer…" also stops a post or a profile save that is still getting ready: looking up relay
// hints, or the newest profile, before the signer is asked (Tron, PR 4200's last low). Throwaway keys; nothing leaves
// this process.
import "./support/no-network.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { cancelSignerRetries } from "../src/signer/signer-retry.js"
import { publishKind } from "../src/net/sync.js"
import { publishOnly } from "../src/net/publish-only.js"
import { saveProfile } from "../src/net/profile-edit.js"
import { setInboxLookup } from "../src/net/inbox-targets.js"
import { pool } from "../src/net/pool.js"

const sk = generateSecretKey(), me = getPublicKey(sk), them = getPublicKey(generateSecretKey())
const wait = ms => new Promise(r => setTimeout(r, ms))
const sent = []
pool.publish = (urls, ev) => { sent.push(ev); return urls.map(() => Promise.resolve("ok")) }
let hints = async () => new Map() // relay hints and inboxes are looked up here, never on a real relay
setInboxLookup(async () => new Map(), (...a) => hints(...a))
const relays = ["wss://one.example"]

/** One thing started, Cancel tapped while `lookup` hangs, then the lookup ends. -> { asked, kept, error } */
async function cancelledWhileReady(start) {
  sent.length = 0
  let go; const looking = new Promise(r => { go = r })
  const s = { asked: 0, looked: 0, kept: 0 }
  const signer = { method: "nip46", signEvent: async t => { s.asked++; return finalizeEvent(structuredClone(t), sk) } }
  const slow = async () => { s.looked++; await looking; return [] }
  hints = async () => { await slow(); return new Map() }
  const vault = { outbox: { event: async () => { s.kept++; return { ok: true, message: "" } }, query: async () => [] } }
  const done = start({ signer, vault, slow }).then(() => null, e => e)
  for (let i = 0; i < 200 && !s.looked; i++) await wait(5)
  assert.ok(s.looked, "it was still getting ready"); assert.equal(s.asked, 0)
  cancelSignerRetries(); go()
  s.error = await done
  return s
}
const stopped = s => { assert.equal(s.error?.cancelled, true, String(s.error)); assert.deepEqual([s.asked, s.kept, sent.length], [0, 0, 0]) }
const tags = [["p", them]]

test("a post looking up its relay hints", async () => stopped(await cancelledWhileReady(({ signer, vault }) => publishKind(vault, signer, me, 1, "hello", relays, tags))))

test("a post to the Relays feed's own relays", async () => stopped(await cancelledWhileReady(({ signer, vault }) => publishOnly(vault, signer, me, 1, "hello", relays, tags))))

test("a profile save looking up the newest profile", async () => stopped(await cancelledWhileReady(({ signer, vault, slow }) =>
  saveProfile({ session: { pubkey: me, method: "nip46" }, signer, vault, account: { relays: { read: relays, write: relays } } }, { name: "" }, { name: "x" },
    { shareList: async () => [], lookup: async () => { await slow(); return { event: undefined, asked: 1, answered: 1, netFound: false, fromNet: true } } }))))

test("the next post after Cancel goes out", async () => {
  sent.length = 0; hints = async () => new Map()
  const signer = { method: "nip46", signEvent: async t => finalizeEvent(structuredClone(t), sk) }
  const r = await publishKind({ outbox: { event: async () => ({ ok: true, message: "" }) } }, signer, me, 1, "hello", relays, tags)
  await r.inbox
  assert.ok(sent.some(e => e.id === r.event.id))
})
