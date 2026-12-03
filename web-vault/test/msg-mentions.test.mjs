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

const { chatMentionPeople, chatMentionText } = await import("../src/components/ChatMentions.jsx")

test("chat @ list: the chat's people only, never you or someone blocked; picks go out as nostr:nprofile", () => {
  const ME = "d4".repeat(32)
  const all = chatMentionPeople("", [ANN, BOB, ME, EVE], { me: ME, blocked: new Set([EVE]) })
  assert.deepEqual([...all].sort(), [ANN, BOB].sort())
  assert.deepEqual(chatMentionPeople("", [], { me: ME }), [])
  const { content, pubkeys } = chatMentionText("hey @Ann and @Bob!", { "@Ann": ANN, "@Bob": BOB }, "wss://groups.example")
  assert.deepEqual(pubkeys, [ANN, BOB])
  const refs = [...content.matchAll(/nostr:(nprofile1[a-z0-9]+)/g)].map(m => nip19.decode(m[1]).data)
  assert.deepEqual(refs, [{ pubkey: ANN, relays: ["wss://groups.example"] }, { pubkey: BOB, relays: ["wss://groups.example"] }])
  assert.match(content, /^hey nostr:nprofile1\S+ and nostr:nprofile1\S+!$/)
  assert.equal(nip19.decode(chatMentionText("@Ann", { "@Ann": ANN }).content.slice(6)).data.relays.length, 0, "a DM names no relay")
})

test("a DM never adds a p tag for a mention: the box sends content only (NIP-17 p tags are the chat)", () => {
  const src = fs.readFileSync(new URL("../src/screens/ConversationScreen.jsx", import.meta.url), "utf8")
  assert.match(src, /mentions\.resolve\(text\.trim\(\)\)\.content/)
  assert.doesNotMatch(src, /pubkeys/)
})

test("messages napplet @: the chat's people only (never you), nprofile written by its own encoder, whole tokens only", () => {
  const html = fs.readFileSync(new URL("../napplets/messages/index.html", import.meta.url), "utf8")
  const box = {}
  vm.runInNewContext(`${html.slice(html.indexOf("// ---- pure"), html.indexOf("// ---- end pure ----"))}\n;Object.assign(box, { nprofileOf, withMentions, mentionCandidates, mentionQuery })`, { box, Date })
  for (const pk of [ANN, BOB, EVE, "00".repeat(32), "ff".repeat(32)]) assert.equal(box.nprofileOf(pk), nip19.nprofileEncode({ pubkey: pk, relays: [] }))
  const names = { [ANN]: "Ann", [BOB]: "Bobby Ann", [EVE]: "Eve" }
  assert.deepEqual([...box.mentionCandidates("ann", [ANN, BOB, EVE], pk => names[pk], EVE)], [ANN, BOB], "starts-with first; you are left out")
  assert.deepEqual([...box.mentionCandidates("", [ANN, EVE], pk => names[pk], EVE)], [ANN])
  assert.deepEqual({ ...box.mentionQuery("hey @An", 7) }, { start: 4, end: 7, query: "An" })
  assert.equal(box.mentionQuery("bob@An", 6), null, "an email-like word is not a mention")
  const out = box.withMentions("@Ann and @Annie and x@Ann", { "@Ann": ANN })
  assert.equal(out, `nostr:${nip19.nprofileEncode({ pubkey: ANN, relays: [] })} and @Annie and x@Ann`)
})
