// Group create and admin tools (Logen 2026-12-03): the pure event builders (net/group-admin.js), the same rules as
// Apple MediaLogic GroupAdminTests (Tory) and Android GroupAdmin (Ted). The live run against a local pyramid is in the PR.
import test from "node:test"
import assert from "node:assert/strict"
import {
  ADMIN_KINDS, DEFAULT_GROUP_RELAY, createTags, deletedIds, deleteGroupTags, deleteMessageTags, detailsOf, editTags, inviteLink, inviteTags, inviteText,
  isGroupAdmin, moderationFilter, newGroupId, newInviteCode, parseInviteLink, removeMemberTags,
} from "../src/net/group-admin.js"
import { groupRef, groupInfo, isValidGroupId } from "../src/net/group-ref.js"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

// JSX and CSS loaded as the other screen tests do (groups-screens.test.mjs).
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
const { typedGroup } = await import("../src/components/GroupJoinSheet.jsx")
const { typedRelay } = await import("../src/components/GroupCreateSheet.jsx")
// The admin screens load (their imports resolve).
await import("../src/components/GroupAdminTools.jsx")
await import("../src/components/GroupInfo.jsx")
await import("../src/screens/GroupChatScreen.jsx")

const ref = groupRef("wss://gang.nostrvault.app", "abc123def456").ref
const PK = "a".repeat(64), RELAY = "b".repeat(64), OTHER = "c".repeat(64)

test("kinds and the default relay match NIP-29 and the apps", () => {
  assert.deepEqual({ ...ADMIN_KINDS }, { removeUser: 9001, editMetadata: 9002, deleteEvent: 9005, createGroup: 9007, deleteGroup: 9008, createInvite: 9009 })
  assert.equal(DEFAULT_GROUP_RELAY, "wss://gang.nostrvault.app")
})

test("ids and codes: right length and alphabet, valid NIP-29 ids, and not all the same", () => {
  const ids = new Set(Array.from({ length: 50 }, () => newGroupId()))
  for (const id of ids) { assert.match(id, /^[a-z0-9]{12}$/); assert.ok(isValidGroupId(id)) }
  assert.ok(ids.size > 45)
  for (let i = 0; i < 50; i++) assert.match(newInviteCode(), /^[a-hj-km-np-z2-9]{10}$/)
  assert.equal(newGroupId(n => new Uint8Array(n)), "aaaaaaaaaaaa")
})

test("a new group's 9002: name, about, picture, open/closed, public; trimmed", () => {
  assert.deepEqual(editTags(ref, { name: " Pals ", about: "hi ", picture: "https://x/p.jpg", closed: false }, null),
    [["h", ref.id], ["name", "Pals"], ["about", "hi"], ["picture", "https://x/p.jpg"], ["open"], ["public"]])
  assert.deepEqual(editTags(ref, { name: "P", about: "", picture: "", closed: true }, null).slice(4), [["closed"], ["public"]])
})

test("an edit is a full replace: every other 39000 field rides along, the old name/flags don't", () => {
  const current = [["d", ref.id], ["name", "Old"], ["about", "old"], ["picture", "https://old"], ["closed"], ["private"], ["livekit"], ["supported_kinds", "9", "7"], ["banner", "https://b"], ["-"]]
  const out = editTags(ref, { name: "New", about: "", picture: "", closed: false }, current)
  assert.deepEqual(out, [["h", ref.id], ["name", "New"], ["about", ""], ["picture", ""], ["open"], ["private"], ["livekit"], ["supported_kinds", "9", "7"], ["banner", "https://b"]])
  assert.ok(!out.some(t => t[0] === "closed" || t[0] === "d" || t[0] === "-"))
  // Another group's 39000 is never the base.
  assert.equal(editTags(ref, { name: "x" }, [["d", "other"], ["name", "o"]]), null)
})

test("the edit sheet starts from the group's info; the id shown as a name isn't sent back", () => {
  const info = groupInfo({ kind: 39000, tags: [["d", ref.id], ["closed"], ["about", "a"]] }, ref)
  assert.deepEqual(detailsOf(info, ref), { name: "", about: "a", picture: "", closed: true })
  assert.deepEqual(detailsOf(null, ref), { name: "", about: "", picture: "", closed: false })
})

test("the other actions' tags", () => {
  assert.deepEqual(createTags(ref), [["h", ref.id]])
  assert.deepEqual(removeMemberTags(ref, PK.toUpperCase()), [["h", ref.id], ["p", PK]])
  assert.deepEqual(deleteMessageTags(ref, "E".repeat(64)), [["h", ref.id], ["e", "e".repeat(64)]])
  assert.deepEqual(inviteTags(ref, "abc"), [["h", ref.id], ["code", "abc"]])
  assert.deepEqual(deleteGroupTags(ref), [["h", ref.id]])
  assert.deepEqual(moderationFilter(ref), { kinds: [9005], "#h": [ref.id], limit: 100 })
})

test("admin only from the relay-signed 39001's list", () => {
  assert.equal(isGroupAdmin({ admins: [{ pubkey: PK, roles: ["admin"] }] }, PK.toUpperCase()), true)
  assert.equal(isGroupAdmin({ admins: [{ pubkey: OTHER, roles: ["admin"] }] }, PK), false)
  assert.equal(isGroupAdmin({ admins: null }, PK), false)
  assert.equal(isGroupAdmin({ admins: [{ pubkey: PK }] }, ""), false)
})

test("invite text and link: the Apple/Android shape, and the Join sheet reads the link back", () => {
  const code = "k7m2pq9xzt"
  assert.equal(inviteLink(ref, code), "nostrvault://group?ref=gang.nostrvault.app'abc123def456&code=k7m2pq9xzt")
  assert.equal(inviteText("Pals", ref, code), `Join Pals in Nostr Vault:\n${inviteLink(ref, code)}\ngang.nostrvault.app'abc123def456\nInvite code: ${code}`)
  assert.deepEqual(parseInviteLink(inviteLink(ref, code)), { ref, code })
  assert.equal(parseInviteLink("https://x"), null)
  assert.equal(parseInviteLink("nostrvault://group?ref=127.0.0.1'x&code=a"), null) // the ref rules still hold
  assert.deepEqual(typedGroup({ link: inviteLink(ref, code), apart: false }), { ref, code })
  assert.deepEqual(typedGroup({ link: "gang.nostrvault.app'abc123def456", apart: false }), { ref })
})

test("a typed relay gets wss:// when it has no scheme", () => {
  assert.equal(typedRelay(" gang.nostrvault.app "), "wss://gang.nostrvault.app")
  assert.equal(typedRelay("ws://localhost:3334"), "ws://localhost:3334")
})

test("a 9005 counts only from the relay's key or a listed admin, and only for this group", () => {
  const ev = (pubkey, h = ref.id) => ({ kind: 9005, pubkey, tags: [["h", h], ["e", "D".repeat(64)], ["e", "not-hex"]] })
  const admins = [{ pubkey: PK, roles: ["admin"] }]
  assert.deepEqual(deletedIds(ev(PK), ref, admins, RELAY), ["d".repeat(64)])
  assert.deepEqual(deletedIds(ev(RELAY), ref, null, RELAY), ["d".repeat(64)])
  assert.deepEqual(deletedIds(ev(OTHER), ref, admins, RELAY), [])
  assert.deepEqual(deletedIds(ev(PK, "other"), ref, admins, RELAY), [])
  assert.deepEqual(deletedIds({ ...ev(PK), kind: 5 }, ref, admins, RELAY), [])
  assert.deepEqual(deletedIds(ev(OTHER), ref, admins, ""), [])
})
