// Messages step 1: nostr:npub / nprofile in DMs and group chats show a name only for someone already known (no fetch),
// in the classic screens (NoteText KnownMention), the group chat's member names, and the desktop Messages napplet.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import vm from "node:vm"
import { registerHooks } from "node:module"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import * as nip19 from "nostr-tools/nip19"
import { mentionedPubkeys, knownNames } from "../src/net/mention-refs.js"
import { dmMessage } from "../src/napplet/dm-dispatch.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, fs.readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { memberNamesWanted, MEMBER_NAMES_MAX } = await import("../src/screens/GroupChatScreen.jsx")

const ANN = "a1".repeat(32), BOB = "b2".repeat(32), EVE = "e3".repeat(32)
const np = pk => nip19.nprofileEncode({ pubkey: pk, relays: ["wss://r.example"] })

test("mentionedPubkeys: npub and nprofile, once each, in order; notes and bad bech32 are not people", () => {
  const text = `hi nostr:${nip19.npubEncode(ANN)} and nostr:${np(BOB)}, again nostr:${nip19.npubEncode(ANN)} nostr:${nip19.noteEncode(EVE)} nostr:npub1notreal`
  assert.deepEqual(mentionedPubkeys(text), [ANN, BOB])
  assert.deepEqual(mentionedPubkeys(""), [])
})

test("knownNames: only people whose profile is already known; a stranger has no entry", () => {
  const profile = pk => (pk === ANN ? { name: "Ann" } : pk === EVE ? { name: "  " } : null)
  const text = `nostr:${nip19.npubEncode(ANN)} nostr:${np(BOB)} nostr:${np(EVE)}`
  assert.deepEqual(knownNames(text, profile), { [ANN]: "Ann" })
  assert.equal(knownNames(`nostr:${np(ANN)}`, () => ({ name: "x".repeat(200) }))[ANN].length, 80)
})

test("NAP-DM messages carry `names` for known mentioned people only, read from memory", () => {
  const asked = []
  const profile = pk => { asked.push(pk); return pk === ANN ? { name: "Ann" } : null }
  const m = dmMessage({ id: "1", peer: ANN, from: ANN, at: 5, content: `see nostr:${np(ANN)} and nostr:${nip19.npubEncode(BOB)}` }, EVE, profile)
  assert.deepEqual(m.names, { [ANN]: "Ann" })
  assert.deepEqual(asked, [ANN, BOB], "asked memory for each, nothing else")
  assert.equal("names" in dmMessage({ id: "2", peer: ANN, from: ANN, at: 5, content: "plain" }, EVE, profile), false)
  assert.equal("names" in dmMessage({ id: "3", peer: ANN, from: ANN, at: 5, content: `nostr:${np(BOB)}` }, EVE, profile), false)
  // dm-dispatch never fetches for a message: lookup is only for conversation rows.
  const src = fs.readFileSync(new URL("../src/net/mention-refs.js", import.meta.url), "utf8")
  assert.doesNotMatch(src, /fetch|pool|lookup|wantProfile/)
})

test("messages napplet: a known name is a button, a stranger a stub, the rest stays text", () => {
  const html = fs.readFileSync(new URL("../napplets/messages/index.html", import.meta.url), "utf8")
  const box = {}
  vm.runInNewContext(`${html.slice(html.indexOf("// ---- pure"), html.indexOf("// ---- end pure ----"))}\n;Object.assign(box, { mentionParts, bubbleKey })`, { box, Date })
  const parts = box.mentionParts(`hi nostr:${np(ANN)}! and nostr:${nip19.npubEncode(BOB)}`, { [ANN]: "Ann" })
  assert.deepEqual(JSON.parse(JSON.stringify(parts)), [
    { text: "hi " }, { pubkey: ANN, name: "Ann", stub: `${np(ANN).slice(0, 12)}…` }, { text: "! and " },
    { pubkey: BOB, name: "", stub: `${nip19.npubEncode(BOB).slice(0, 12)}…` },
  ])
  assert.deepEqual(JSON.parse(JSON.stringify(box.mentionParts("no refs", {}))), [{ text: "no refs" }])
  assert.deepEqual(JSON.parse(JSON.stringify(box.mentionParts("nostr:npub1bad", {}))), [{ text: "nostr:npub1bad" }], "bad bech32 stays text")
  // A name arriving later redraws the bubble.
  assert.notEqual(box.bubbleKey({ id: "1" }, true), box.bubbleKey({ id: "1", names: { [ANN]: "Ann" } }, true))
})

test("a group chat loads its members' names (senders first), capped", () => {
  const st = { messages: [{ from: BOB }, { from: ANN }], members: [{ pubkey: EVE }, { pubkey: ANN }] }
  assert.deepEqual(memberNamesWanted(st), [ANN, BOB, EVE])
  assert.deepEqual(memberNamesWanted(undefined), [])
  const big = { messages: [], members: Array.from({ length: 500 }, (_, i) => ({ pubkey: i.toString(16).padStart(64, "0") })) }
  assert.equal(memberNamesWanted(big).length, MEMBER_NAMES_MAX)
})

test("the Messages pane answers napplet:profile/show itself (no Reader needed), for a pubkey only", async () => {
  const { profileShow } = await import("../src/napplet/profile-show.js")
  const went = []
  const h = profileShow(pk => went.push(pk))
  assert.equal(h.archetype, "profile"); assert.deepEqual(h.actions, ["show"])
  assert.deepEqual(h.deliver({ pubkey: ANN }), { ok: true })
  assert.equal(h.deliver({ pubkey: "nope" }).ok, false)
  assert.equal(h.deliver(null).ok, false)
  assert.deepEqual(went, [ANN])
})
