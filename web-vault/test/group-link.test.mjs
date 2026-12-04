// One-tap join part 1: the shared group link (net/group-link.js), the Android format (Ted, nv-web 12-04), the Join
// sheet reading any of it back, the code riding through the desktop/phone routes, and a group naddr in a note.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { decode, naddrEncode } from "nostr-tools/nip19"
import { groupAppLink, groupNaddr, groupPageHash, groupShareText, groupShareUrl, parseGroupLink } from "../src/net/group-link.js"
import { groupRef } from "../src/net/group-ref.js"
import { deskRedirect, parseHash, phoneRedirect } from "../src/desktop/routes.js"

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

const ref = groupRef("wss://gang.nostrvault.app", "abc123def456").ref
const PK = "b".repeat(64)

test("the naddr: kind 39000, d = id, the relay, author = the relay's key; none without a key", () => {
  const d = decode(groupNaddr(ref, PK))
  assert.deepEqual([d.type, d.data.kind, d.data.identifier, d.data.relays, d.data.pubkey], ["naddr", 39000, "abc123def456", ["wss://gang.nostrvault.app"], PK])
  assert.equal(groupNaddr(ref, ""), "")
  assert.equal(groupNaddr(ref, "nope"), "")
})

test("the links and share text: https /g/ first, app link, host'id, code line only with a code", () => {
  const na = groupNaddr(ref, PK)
  assert.equal(groupShareUrl(ref, PK), `https://nostrvault.app/g/${na}`)
  assert.equal(groupShareUrl(ref, PK, "k7m2"), `https://nostrvault.app/g/${na}?code=k7m2`)
  assert.equal(groupShareUrl(ref, ""), "https://nostrvault.app/g/gang.nostrvault.app'abc123def456".replace("'", "%27"))
  assert.equal(groupAppLink(ref, PK, "k7m2"), `nostrvault://group?ref=${na}&code=k7m2`)
  assert.equal(groupAppLink(ref, ""), "nostrvault://group?ref=gang.nostrvault.app%27abc123def456")
  assert.equal(groupShareText("Pals", ref, PK, "k7m2"),
    `Join Pals in Nostr Vault:\nhttps://nostrvault.app/g/${na}?code=k7m2\nnostrvault://group?ref=${na}&code=k7m2\ngang.nostrvault.app'abc123def456\nInvite code: k7m2`)
  assert.equal(groupShareText("Pals", ref, PK).split("\n").length, 4, "no code line without a code")
})

test("parse: every line of the share text, the /g/ link with and without code, old ref=host'id links, naddr, host'id", () => {
  for (const pk of [PK, ""]) {
    const text = groupShareText("Pals", ref, pk, "k7m2")
    assert.deepEqual(parseGroupLink(text), { ref, code: "k7m2" }, "the whole text")
    for (const line of text.split("\n").slice(1, 4)) assert.deepEqual(parseGroupLink(line).ref, ref, line)
    assert.deepEqual(parseGroupLink(groupShareUrl(ref, pk)), { ref, code: "" })
  }
  assert.deepEqual(parseGroupLink("gang.nostrvault.app'abc123def456\nInvite code: zz9"), { ref, code: "zz9" }, "host'id plus the code line")
  assert.deepEqual(parseGroupLink("nostrvault://group?ref=gang.nostrvault.app'abc123def456&code=k7m2pq9xzt"), { ref, code: "k7m2pq9xzt" }, "the old invite link")
  assert.deepEqual(parseGroupLink(`nostr:${groupNaddr(ref, PK)}`), { ref, code: "" })
  assert.equal(parseGroupLink("https://nostrvault.app/p/npub1xyz"), null)
  assert.equal(parseGroupLink("https://x"), null)
  assert.equal(parseGroupLink("nostrvault://group?ref=127.0.0.1'x&code=a"), null, "the ref rules still hold")
  assert.equal(parseGroupLink(`https://nostrvault.app/g/${encodeURIComponent("n.fips'x")}`), null, "no mesh relay")
  const other = naddrEncode({ kind: 30023, pubkey: PK, identifier: "x", relays: ["wss://a.example.com"] })
  assert.equal(parseGroupLink(`https://nostrvault.app/g/${other}`), null, "an article's naddr isn't a group")
})

test("the Join sheet takes the whole pasted share text, code included", () => {
  assert.deepEqual(typedGroup({ link: groupShareText("Pals", ref, PK, "k7m2"), apart: false }), { ref, code: "k7m2" })
  assert.deepEqual(typedGroup({ link: "gang.nostrvault.app'abc123def456", apart: false }), { ref })
})

test("the invite code rides the group's address on a wide window and back", () => {
  const hash = groupPageHash(ref, "k7m2")
  assert.equal(parseHash(hash).params.get("code"), "k7m2")
  const desk = deskRedirect(hash, "#/feed")
  assert.equal(parseHash(desk).params.get("code"), "k7m2")
  assert.equal(phoneRedirect(desk), hash)
  assert.equal(parseHash(deskRedirect(groupPageHash(ref), "#/feed")).params.get("code"), null)
})

test("a group's naddr in a note links to the group's page (its preview), not a quote card", async () => {
  const { NoteText } = await import("../src/components/NoteText.jsx")
  const na = groupNaddr(ref, PK)
  const kids = NoteText({ content: `come chat nostr:${na}`, tags: [], author: PK }).props.children[0]
  const link = kids.find(k => k?.props?.class === "mention group-link")
  assert.ok(link, JSON.stringify(kids.map(k => k?.props?.class ?? typeof k)))
  assert.equal(link.props.href, groupPageHash(ref))
  const article = naddrEncode({ kind: 30023, pubkey: PK, identifier: "x", relays: ["wss://a.example.com"] })
  const other = NoteText({ content: `read nostr:${article}`, tags: [], author: PK }).props.children[0]
  assert.ok(!other.some(k => k?.props?.class === "mention group-link"), "an article stays a quote")
})
