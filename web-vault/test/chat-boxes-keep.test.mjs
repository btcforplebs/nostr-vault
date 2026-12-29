// A chat's half-written message outlives its screen, and a send that ends badly gives it back (web bug hunt 2026-12-22,
// #11, #15, #16, #17, #45). The real conversation and group screens, an in-memory group relay and throwaway keys.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { after, before } from "node:test"
import assert from "node:assert/strict"
import { createHash } from "node:crypto"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { setRelayAuth } from "../src/net/relay-auth.js"
import { getGroups, groupNet, groupTimings, joinGroup, resetGroups, startGroups } from "../src/net/groups.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { nip29Relays } from "./nip29-fake-relay.mjs"
import { saveSession } from "../src/session.js"
const { ConversationScreen } = await import("../src/screens/ConversationScreen.jsx")
const { GroupChatScreen } = await import("../src/screens/GroupChatScreen.jsx")
const { currentToasts } = await import("../src/components/Toast.jsx")

const GIF = Buffer.from("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7", "base64")
const gif = name => new File([GIF], name, { type: "image/gif" })
URL.createObjectURL = () => "blob:local"; URL.revokeObjectURL = () => {}
const until = async f => { for (let i = 0; i < 100 && !f(); i++) await new Promise(r => setTimeout(r, 20)); return f() }

const sk = generateSecretKey(), me = getPublicKey(sk), RELAY = "wss://groups.test"
const servers = finalizeEvent({ kind: 10063, created_at: 1_700_000_000, tags: [["server", "https://media.example"]], content: "" }, sk)
const route = { query: async f => (f.kinds?.includes(10063) ? [servers] : []), event: async () => ({ ok: true, message: "" }), subscribe: () => () => {}, req: () => () => {} }
let gate = null // while set, a group message's signature waits for it: gate(true) signs, gate(false) refuses
let held = []
const signer = { method: "nip46", crypto: { encrypt: async () => "x", decrypt: async () => "x", encrypt04: async () => "x", decrypt04: async () => "x" },
  signEvent: async t => { if (gate && t.kind === 9) { const yes = await new Promise(r => held.push(r)); if (!yes) throw new Error("no") } return finalizeEvent(t, sk) } }
const ctx = { session: { pubkey: me, method: "nip46" }, signer, vault: { outbox: route, inbox: route, feed: route, chat: route }, account: { follows: [], relays: { read: [], write: [], listed: [] } } }
const ref = groupRef(RELAY, "study").ref, key = groupKey(ref)
const box = c => c.first("textarea")
const submit = c => c.fire(c.first("form"), "submit")
const pick = (c, f) => c.fire(c.root.all(n => n.localName === "input" && n.attributes.type === "file")[0], "change", { currentTarget: { files: [f] } })
const photos = c => c.root.all(n => n.localName === "img" && (n.src ?? n.attributes.src) === "blob:local").length

const realWS = pool._WebSocket
before(async () => {
  const relaySk = generateSecretKey(), log = [], R = nip29Relays({ log, relaySk })
  pool._WebSocket = R.Sock
  groupTimings.send = 600; groupTimings.join = 900; groupTimings.connect = 500; groupTimings.nip11 = 300
  groupNet.fetch = async () => ({ json: async () => ({ pubkey: getPublicKey(relaySk) }) })
  R.group(RELAY, "study")
  setRelayAuth({ session: ctx.session, signer }); startGroups(ctx)
  assert.equal((await joinGroup(ref, "")).state, "joined")
})
after(() => { pool._WebSocket = realWS; resetGroups(); pool.destroy() })
const said = () => getGroups().groups.get(key)?.messages.map(m => m.text) ?? []

test("a private message half-written, with its photo, is there on coming back; another person's box is empty", async () => {
  const peer = getPublicKey(generateSecretKey()), other = getPublicKey(generateSecretKey())
  let c = await draw(ConversationScreen, { ctx, peer })
  await c.type(box(c), "half a thought"); await pick(c, gif("a.gif")); c.unmount()
  c = await draw(ConversationScreen, { ctx, peer: other })
  assert.equal(box(c).value, ""); assert.equal(photos(c), 0); c.unmount()
  c = await draw(ConversationScreen, { ctx, peer })
  assert.equal(box(c).value, "half a thought"); assert.equal(photos(c), 1); c.unmount()
})

test("a group message half-written, with its photo, is there on coming back", async () => {
  let c = await draw(GroupChatScreen, { ctx, groupKey: key })
  await c.type(box(c), "half a thought"); await pick(c, gif("a.gif")); c.unmount()
  c = await draw(GroupChatScreen, { ctx, groupKey: key })
  assert.equal(box(c).value, "half a thought"); assert.equal(photos(c), 1)
  await c.type(box(c), ""); await c.press("×"); c.unmount()
})

test("the signer refuses a group message while the next is being typed: both are in the box", async () => {
  gate = true; held = []
  const c = await draw(GroupChatScreen, { ctx, groupKey: key })
  await c.type(box(c), "first"); await submit(c)
  assert.equal(box(c).value, "")
  await c.type(box(c), "second"); held.shift()(false); await settle()
  assert.equal(box(c).value, "first\nsecond"); assert.match(c.text(), /Not signed/i)
  await c.type(box(c), ""); gate = null; c.unmount()
})

test("the signer approves it: the next one stays in the box", async () => {
  gate = true; held = []
  const c = await draw(GroupChatScreen, { ctx, groupKey: key })
  await c.type(box(c), "approved"); await submit(c)
  await c.type(box(c), "still typing"); held.shift()(true); await settle()
  assert.equal(box(c).value, "still typing")
  assert.ok(await until(() => said().includes("approved")))
  await c.type(box(c), ""); gate = null; c.unmount()
})

const mediaServer = () => { // answers an upload when told to
  const up = {}
  up.answer = new Promise(r => { up.finish = ok => r(ok) })
  globalThis.fetch = async (_url, o) => {
    if (o?.method !== "PUT") return { ok: true, status: 200, headers: { get: () => null } }
    up.started = true
    const sha256 = createHash("sha256").update(o.body).digest("hex")
    if (!await up.answer) return { ok: false, status: 403, headers: { get: () => "Not today" } }
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ url: `https://media.example/${sha256}.gif`, sha256, type: "image/gif" }) }
  }
  return up
}

test("a group photo that fails after they left: a pill says so, and the chat still has it and why", async () => {
  const up = mediaServer()
  let c = await draw(GroupChatScreen, { ctx, groupKey: key })
  await c.type(box(c), "look"); await pick(c, gif("b.gif")); submit(c)
  assert.ok(await until(() => up.started)); c.unmount()
  c = await draw(GroupChatScreen, { ctx, groupKey: key })
  assert.match(c.text(), /Uploading…/, "back while it's going: still shown"); c.unmount()
  up.finish(false); await settle()
  assert.ok(currentToasts().some(t => /Not sent to .*Your message is still in the chat\./.test(t.message)))
  c = await draw(GroupChatScreen, { ctx, groupKey: key })
  assert.match(c.text(), /Nothing was sent/); assert.equal(box(c).value, "look"); assert.equal(photos(c), 1)
  await c.type(box(c), ""); await c.press("×"); c.unmount()
})

test("Cancel stops a group upload: nothing is sent, and the words and photo stay", async () => {
  const up = mediaServer()
  const c = await draw(GroupChatScreen, { ctx, groupKey: key })
  await c.type(box(c), "never mind"); await pick(c, gif("c.gif")); submit(c)
  assert.ok(await until(() => up.started)); await settle(1)
  await c.press("Cancel")
  assert.match(c.text(), /Stopped\. Nothing was sent\./)
  up.finish(true); await settle()
  assert.equal(box(c).value, "never mind"); assert.equal(photos(c), 1)
  assert.ok(!said().some(t => t.includes("never mind"))); assert.equal(getGroups().outgoing.length, 0)
  await c.type(box(c), ""); await c.press("×"); c.unmount()
})

test("in a group, Return is a new line on a touch screen and sends with a mouse", async () => {
  const c = await draw(GroupChatScreen, { ctx, groupKey: key })
  let sent = 0
  const enter = async touch => {
    globalThis.matchMedia = () => ({ matches: touch, addEventListener() {}, removeEventListener() {} })
    const b = box(c); b.form = { requestSubmit: () => sent++ }
    await c.fire(b, "keydown", { key: "Enter" })
  }
  await enter(true); assert.equal(sent, 0)
  await enter(false); assert.equal(sent, 1)
  delete globalThis.matchMedia; c.unmount()
})

test("switching account with a message unsent asks first; staying keeps the account", async () => {
  const { switchAccount } = await import("../src/signer/accounts.js"), { NOT_SWITCHED } = await import("../src/net/unsent.js")
  const other = { pubkey: getPublicKey(generateSecretKey()), method: "readonly" }
  saveSession(ctx.session)
  gate = true; held = []
  const c = await draw(GroupChatScreen, { ctx, groupKey: key })
  await c.type(box(c), "waiting"); await submit(c)
  let asked = 0, reloads = 0
  const go = yes => { globalThis.confirm = () => { asked++; return yes }; return switchAccount({ account: other, reload: () => reloads++ }) }
  await assert.rejects(go(false), new RegExp(NOT_SWITCHED)); assert.equal(reloads, 0)
  await go(true); assert.equal(reloads, 1); assert.equal(asked, 2)
  saveSession(ctx.session); held.shift()(false); await settle(); await c.type(box(c), "")
  await go(false); assert.equal(asked, 2, "nothing unsent: no question")
  gate = null; c.unmount()
})
