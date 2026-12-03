// Groups rebuild W2: what the Groups section, the chat and the info show, and the group chat's address on phone and
// desktop. The screens' pure parts; the engine is tested in groups-engine.test.mjs.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { deskRedirect, phoneRedirect, sideOf, parseHash } from "../src/desktop/routes.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"

// JSX and CSS loaded as the other screen tests do (account-switch.test.mjs); only the screens' helpers are used here.
registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { groupHash, rowLine } = await import("../src/components/GroupsSection.jsx")
const { refOfKey, chatRows } = await import("../src/screens/GroupChatScreen.jsx")
const { memberRows } = await import("../src/components/GroupInfo.jsx")
const { typedGroup } = await import("../src/components/GroupJoinSheet.jsx")

const ref = groupRef("wss://groups.example.com/sub", "study_1").ref
const key = groupKey(ref)

test("a group's address: #/group/<encoded key> on a phone, ?group= beside Messages on a wide window, both ways", () => {
  const hash = `#/group/${encodeURIComponent(key)}`
  assert.equal(groupHash(ref), hash)
  const desk = deskRedirect(hash, "#/feed")
  assert.equal(parseHash(desk).route, "messages")
  assert.equal(parseHash(desk).params.get("group"), key)
  assert.equal(phoneRedirect(desk), hash)
  assert.equal(sideOf("group"), "messages")
  assert.equal(deskRedirect("#/group/%E0%A4%A", "#/feed"), null, "a key that doesn't decode is left alone")
})

test("the chat's key splits back into its relay and id", () => {
  assert.deepEqual(refOfKey(key), ref)
  assert.equal(refOfKey("no-quote"), null)
})

test("the chat: the group's messages, then yours still sending or failed, this group's only", () => {
  const st = { messages: [{ id: "a", from: "p", text: "hi", at: 1, mine: false }] }
  const other = groupRef("wss://other.example", "x").ref
  const out = [
    { id: "b", ref, text: "mine", at: 2, state: "sending", reason: "" },
    { id: "c", ref, text: "nope", at: 3, state: "failed", reason: "Closed" },
    { id: "d", ref: other, text: "elsewhere", at: 4, state: "sending" },
  ]
  assert.deepEqual(chatRows(st, out, ref).map(r => [r.text, r.state ?? "in"]), [["hi", "in"], ["mine", "sending"], ["nope", "failed"]])
})

test("a row says why a group can't be shown before anything else", () => {
  const g = (st, relay = { state: "connected" }) => ({ groups: new Map([[key, st]]), relay: () => relay })
  assert.deepEqual(rowLine(g({ problem: "Restricted", messages: [] }), { ref }), { text: "Restricted", trouble: true })
  assert.equal(rowLine(g({ messages: [] }, { state: "down", reason: "Can't reach groups.example.com." }), { ref }).text, "Can't reach groups.example.com.")
  assert.equal(rowLine(g({ messages: [{ text: "yo", at: 5, mine: true }] }), { ref }).text, "You: yo")
  assert.equal(rowLine(g({ messages: [], loaded: true }), { ref }).text, "No messages yet")
  assert.equal(rowLine(g(undefined), { ref }).text, "Loading…")
})

test("members: admins first with their roles; hidden by the relay is null, not 0", () => {
  assert.equal(memberRows({ members: null }), null)
  const rows = memberRows({ members: [{ pubkey: "b" }, { pubkey: "a" }], admins: [{ pubkey: "a", roles: ["admin"] }] })
  assert.deepEqual(rows, [{ pubkey: "a", roles: ["admin"] }, { pubkey: "b", roles: [] }])
})

test("the Join sheet reads a link or a relay and id, and says why it can't", () => {
  assert.deepEqual(typedGroup({ link: "groups.example.com'g", apart: false }).ref, { relay: "wss://groups.example.com", id: "g" })
  assert.deepEqual(typedGroup({ relay: "groups.example.com", id: "g", apart: true }).ref, { relay: "wss://groups.example.com", id: "g" })
  assert.match(typedGroup({ link: "abc.fips'g", apart: false }).error, /Mesh/)
  assert.match(typedGroup({ relay: "127.0.0.1:2929", id: "g", apart: true }).error, /this computer/)
  assert.match(typedGroup({ link: "hello", apart: false }).error, /isn't a group link/)
})
