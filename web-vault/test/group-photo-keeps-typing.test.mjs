// What's typed in a group's form while its photo goes up stays (web bug hunt 2026-12-22, #9). The real New group sheet;
// the media server is a pretend one that answers when told to.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { createHash } from "node:crypto"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
const { GroupCreateSheet } = await import("../src/components/GroupCreateSheet.jsx")

const sk = generateSecretKey(), me = getPublicKey(sk)
const servers = finalizeEvent({ kind: 10063, created_at: 1_700_000_000, tags: [["server", "https://media.example"]], content: "" }, sk)
const route = { query: async f => (f.kinds?.includes(10063) ? [servers] : []), event: async () => ({ ok: true, message: "" }) }
const ctx = { session: { pubkey: me }, signer: { signEvent: async t => finalizeEvent(t, sk) }, vault: { outbox: route, feed: route }, account: { relays: { read: [], write: [], listed: [] }, follows: [] } }
const GIF = Buffer.from("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7", "base64")

test("name, About and Closed typed while the photo uploads all stay, and the photo is added", async () => {
  let answer, made = null
  const up = new Promise(r => { answer = r })
  let link
  globalThis.fetch = async (_url, o) => {
    if (o?.method !== "PUT") return { ok: true, status: 200, headers: { get: () => null } }
    const sha256 = createHash("sha256").update(o.body).digest("hex")
    link = `https://media.example/${sha256}.gif`
    await up
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ url: link, sha256, type: "image/gif" }) }
  }
  const c = await draw(GroupCreateSheet, { ctx, onClose() {}, onCreated() {}, create: async (_relay, d) => { made = d; return { state: "refused", reason: "test" } } })
  const input = test => c.root.all(n => n.localName === "input" && test(n))
  const nameBox = () => input(n => n.attributes.placeholder === "Group name" || n.placeholder === "Group name")[0]
  await c.type(nameBox(), "First")
  const file = input(n => (n.type ?? n.attributes.type) === "file")[0]
  await c.fire(file, "change", { currentTarget: { files: [new File([GIF], "a.gif", { type: "image/gif" })] } })
  for (let i = 0; i < 50 && !link; i++) await settle(1)
  assert.ok(link, "the upload is under way")
  await c.type(nameBox(), "Second thoughts")
  await c.type(c.first("textarea"), "What it's for")
  await c.fire(input(n => (n.type ?? n.attributes.type) === "radio")[1], "change")
  answer(); await settle()
  await c.fire(c.first("form"), "submit")
  assert.deepEqual(made, { name: "Second thoughts", about: "What it's for", picture: link, closed: true })
  c.unmount()
})
