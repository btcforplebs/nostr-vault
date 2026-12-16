// Group info's members as a read-only tree of who invited whom (net/group-member-tree.js, GroupMemberTree.jsx; Apple
// #3779 RelayMemberTreeTests), and group links in a post opening the group's preview (NoteText, postGroupLink).
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { npubEncode } from "nostr-tools/nip19"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import {
  LIST_BODY, RPC_TYPE, clearTreeCache, flatRows, inviterLine, invitersFromReason, invitersFromResponse, loadInviters,
  managementUrl, treeNet, treeRows,
} from "../src/net/group-member-tree.js"
import { groupAppLink, groupNaddr, groupPageHash, groupShareUrl, postGroupLink } from "../src/net/group-link.js"
import { groupRef } from "../src/net/group-ref.js"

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

const [A, B, C, D, E] = ["a", "b", "c", "d", "e"].map(ch => ch.repeat(64))

test("reason: root left out, npubs and hex read, duplicates once, anything else nothing", () => {
  assert.deepEqual(invitersFromReason("invited by root"), [])
  assert.deepEqual(invitersFromReason(`invited by nostr:${npubEncode(A)}, root, ${npubEncode(B)}, nostr:${npubEncode(A)}`), [A, B])
  assert.deepEqual(invitersFromReason(`Invited by ${C}`), [C])
  assert.deepEqual(invitersFromReason("banned for spam"), [])
  assert.deepEqual(invitersFromReason(undefined), [])
})

test("response: result list read, an error or non-list is null", () => {
  const m = invitersFromResponse({ result: [{ pubkey: A.toUpperCase(), reason: "invited by root" }, { pubkey: B, reason: `invited by nostr:${npubEncode(A)}` }, { pubkey: "x" }] })
  assert.deepEqual([...m], [[A, []], [B, [A]]])
  assert.equal(invitersFromResponse({ error: "unauthorized" }), null)
  assert.equal(invitersFromResponse({ result: null }), null)
  assert.equal(invitersFromResponse(null), null)
})

test("tree: under the first inviter shown, depth, a gone inviter lifts to the top, a loop still shows everyone", () => {
  const inv = new Map([[A, []], [B, [A]], [C, [B, E]], [D, [E]], [E, []]])
  // E isn't a member here: D goes to the top, C stays under B.
  const rows = treeRows([A, B, C, D], inv)
  assert.deepEqual(rows.map(r => [r.pubkey, r.depth, r.parent]), [[A, 0, ""], [B, 1, A], [C, 2, B], [D, 0, ""]])
  const name = k => k[0].toUpperCase()
  assert.equal(inviterLine(rows[2], name), "Also invited by E")
  assert.equal(inviterLine(rows[3], name), "Invited by E")
  assert.equal(inviterLine(rows[1], name), "")
  const loop = treeRows([A, B], new Map([[A, [B]], [B, [A]]]))
  assert.deepEqual(loop.map(r => r.pubkey).sort(), [A, B])
  assert.deepEqual(flatRows([B, A]).map(r => [r.pubkey, r.depth]), [[B, 0], [A, 0]])
})

test("management URL: the relay's own address over http(s), path kept", () => {
  assert.equal(managementUrl("wss://gang.nostrvault.app"), "https://gang.nostrvault.app/")
  assert.equal(managementUrl("wss://Relay.Example.com/groups/"), "https://relay.example.com/groups")
  assert.equal(managementUrl("ws://127.0.0.1:3391"), "http://127.0.0.1:3391/")
  assert.equal(managementUrl("https://x.example.com"), null)
})

test("load: one signed POST (27235 u/method/payload), read once per minute, null on an error or a read-only account", async () => {
  clearTreeCache()
  const sk = generateSecretKey(), me = getPublicKey(sk)
  const signer = { signEvent: async t => finalizeEvent(t, sk) }
  const calls = []
  treeNet.fetch = async (url, init) => {
    calls.push({ url, init })
    return { ok: true, text: async () => JSON.stringify({ result: [{ pubkey: B, reason: `invited by nostr:${npubEncode(A)}` }] }) }
  }
  const got = await loadInviters({ relay: "wss://p.example.com", account: me, signer })
  assert.deepEqual([...got], [[B, [A]]])
  assert.equal(calls.length, 1)
  const { url, init } = calls[0]
  assert.equal(url, "https://p.example.com/")
  assert.equal(init.method, "POST")
  assert.equal(init.body, LIST_BODY)
  assert.equal(init.headers["Content-Type"], RPC_TYPE)
  const ev = JSON.parse(Buffer.from(init.headers.Authorization.slice(6), "base64").toString())
  assert.ok(verifyEvent(ev))
  assert.equal(ev.kind, 27235)
  assert.deepEqual(ev.tags.slice(0, 2), [["u", url], ["method", "POST"]])
  const hash = Buffer.from(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(LIST_BODY))).toString("hex")
  assert.deepEqual(ev.tags[2], ["payload", hash])
  await loadInviters({ relay: "wss://p.example.com", account: me, signer })
  assert.equal(calls.length, 1, "kept for a minute")
  treeNet.fetch = async () => ({ ok: true, text: async () => JSON.stringify({ error: "method not supported" }) })
  assert.equal(await loadInviters({ relay: "wss://q.example.com", account: me, signer }), null)
  assert.equal(await loadInviters({ relay: "wss://r.example.com", account: me, signer: { readOnly: true } }), null)
  // A signer that signs as another key is never sent.
  let sent = 0
  treeNet.fetch = async () => { sent++; return { ok: true, text: async () => "{}" } }
  const other = generateSecretKey()
  assert.equal(await loadInviters({ relay: "wss://s.example.com", account: me, signer: { signEvent: async t => finalizeEvent(t, other) } }), null)
  assert.equal(sent, 0)
})

test("tree mode: a kept key reads at once, a signer app waits for a tap, read-only stays flat", async () => {
  const { treeMode } = await import("../src/components/GroupMemberTree.jsx")
  assert.equal(treeMode({ method: "local" }, true), "auto")
  assert.equal(treeMode({ method: "nip46" }, true), "ask")
  assert.equal(treeMode({ method: "nip07" }, true), "ask")
  assert.equal(treeMode({ method: "readonly" }, false), "none")
})

const ref = groupRef("wss://gang.nostrvault.app", "abc123def456").ref
const PK = "f".repeat(64)

test("post links: the site's /g/ link and the app link are group links; another site's /g/ is not", () => {
  assert.deepEqual(postGroupLink(groupShareUrl(ref, PK, "k7m2")), { ref, code: "k7m2" })
  assert.deepEqual(postGroupLink(groupAppLink(ref, PK)), { ref, code: "" })
  assert.deepEqual(postGroupLink("https://www.nostrvault.app/g/gang.nostrvault.app%27abc123def456"), { ref, code: "" })
  assert.equal(postGroupLink("https://boards.example.com/g/gang.nostrvault.app%27abc123def456"), null)
  assert.equal(postGroupLink("https://nostrvault.app/docs/groups"), null)
  assert.equal(postGroupLink("https://nostrvault.app/g/x/y"), null)
})

test("a group link in a post opens the group's page (preview, one Join); no link card, no new tab", async () => {
  const { NoteText, cardLinks } = await import("../src/components/NoteText.jsx")
  for (const [link, code] of [[groupShareUrl(ref, PK, "k7m2"), "k7m2"], [groupAppLink(ref, PK), ""], [`nostr:${groupNaddr(ref, PK)}`, ""]]) {
    const kids = NoteText({ content: `join us ${link} today`, tags: [], author: PK, linkCards: true }).props.children
    const text = kids[0]
    const a = text.find(k => k?.props?.class === "mention group-link")
    assert.ok(a, link)
    assert.equal(a.props.href, groupPageHash(ref, code))
    assert.equal(a.props.target, undefined)
    assert.equal(kids.at(-1).length, 0, "no link card")
  }
  assert.deepEqual(cardLinks(["", groupShareUrl(ref, PK), ""]), [])
  // A nostrvault:// link that names no group stays text, never an <a>.
  const odd = NoteText({ content: "see nostrvault://group?ref=nope", tags: [], author: PK }).props.children[0]
  assert.ok(!odd.some(k => k?.type === "a"))
})

test("a one-line feed row: group links leave the text and the link chip, and get their own chip to the preview", async () => {
  const { groupLinksInText } = await import("../src/net/group-link.js")
  const { linkUrls, textParts } = await import("../src/components/CondensedNote.jsx")
  const content = `hi ${groupShareUrl(ref, PK, "k7m2")} and ${groupAppLink(ref, PK)} and nostr:${groupNaddr(ref, PK)}. also https://example.com/a`
  const found = groupLinksInText(content)
  assert.equal(found.length, 1, "once per group")
  assert.deepEqual(found[0].ref, ref)
  assert.equal(found[0].code, "k7m2")
  assert.deepEqual(linkUrls({ content }), ["https://example.com/a"])
  assert.equal(textParts(content).join(""), "hi and and . also")
  assert.deepEqual(groupLinksInText("read https://blog.example.com/g/abc"), [])
})
