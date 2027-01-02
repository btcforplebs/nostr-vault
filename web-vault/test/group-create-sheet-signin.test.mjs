// The New group sheet while a bunker account's signer is asked to sign in to the relay (Logen 2027-01-02): it says to
// approve it in the signer app; a sign-in that didn't happen says to approve it and tap Create again, with what was typed
// still there.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
const { GroupCreateSheet } = await import("../src/components/GroupCreateSheet.jsx")
const { CREATE_SIGN_IN_NEEDED } = await import("../src/net/relay-auth.js")

const sk = generateSecretKey(), me = getPublicKey(sk)
const route = { query: async () => [], event: async () => ({ ok: true, message: "" }) }
const ctx = { session: { pubkey: me }, signer: { signEvent: async t => finalizeEvent(t, sk) }, vault: { outbox: route, feed: route }, account: { relays: { read: [], write: [], listed: [] }, follows: [] } }
const WAITING = "Approve the sign-in in your signer app."

test("waiting for the signer, then declined: the two messages, and the name stays", async () => {
  let finish
  const create = async (_relay, _d, { onAsk }) => { onAsk(); return new Promise(r => { finish = r }) }
  const c = await draw(GroupCreateSheet, { ctx, onClose() {}, onCreated() {}, create })
  const nameBox = c.root.all(n => n.localName === "input" && (n.attributes.placeholder === "Group name" || n.placeholder === "Group name"))[0]
  await c.type(nameBox, "Walkers")
  assert.ok(!c.text().includes(WAITING))
  await c.fire(c.first("form"), "submit")
  assert.ok(c.text().includes(WAITING))
  finish({ state: "failed", reason: CREATE_SIGN_IN_NEEDED }); await settle()
  assert.ok(!c.text().includes(WAITING))
  assert.ok(c.text().includes(CREATE_SIGN_IN_NEEDED))
  assert.ok(!c.text().includes("Not created:"), "said as it is, not as a relay's refusal")
  assert.equal(nameBox.value, "Walkers")
  c.unmount()
})

test("a create that never asks the signer shows no signer message", async () => {
  const create = async () => ({ state: "failed", reason: "Only members of this relay can create a group" })
  const c = await draw(GroupCreateSheet, { ctx, onClose() {}, onCreated() {}, create })
  const nameBox = c.root.all(n => n.localName === "input" && (n.attributes.placeholder === "Group name" || n.placeholder === "Group name"))[0]
  await c.type(nameBox, "Walkers")
  await c.fire(c.first("form"), "submit")
  assert.ok(!c.text().includes(WAITING))
  assert.ok(c.text().includes("Not created: Only members of this relay can create a group"))
  c.unmount()
})
