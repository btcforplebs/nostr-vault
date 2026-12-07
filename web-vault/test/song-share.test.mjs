// Sharing a Nostr song (RESEARCH/NV_MUSIC_TAB_CHECK_2026_12_07.md fixes 4, 5; Apple SongShareTests #3221): the naddr
// and its relay hints, the link, the note "Post about this" starts with, the q tags a post gets for the songs it
// embeds, the composer seed, and a quoted song drawn as a card. Throwaway keys; nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { decode } from "nostr-tools/nip19"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { MAX_HINTS, songAddress, songLink, songNaddr, songNoteText, songQuoteTags } from "../src/readers/song-share.js"
import { composeWith, seeded, takeSeed } from "../src/screens/compose/compose-seed.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { buildPost } = await import("../src/screens/ComposeScreen.jsx")

const pk = getPublicKey(generateSecretKey())
const address = `36787:${pk}:01048995-abc`

test("a song address parses; anything else doesn't", () => {
  assert.deepEqual(songAddress(address), { kind: 36787, pubkey: pk, d: "01048995-abc" })
  assert.deepEqual(songAddress(`31337:${pk}:a:b`).d, "a:b", "a d with colons stays whole")
  assert.equal(songAddress(`30311:${pk}:x`), null, "a live stream is not a song")
  assert.equal(songAddress(`36787:${pk}:`), null)
  assert.equal(songAddress("36787:nothex:x"), null)
})

test("the naddr hints at most three public relays, once each, never loopback or LAN", () => {
  const naddr = songNaddr(address, ["ws://localhost:3355", "wss://relay.primal.net", "wss://relay.primal.net/", "wss://192.168.1.4",
    "wss://relay.btcforplebs.com", "wss://a.example.org", "wss://b.example.org"])
  const { type, data } = decode(naddr)
  assert.equal(type, "naddr")
  assert.deepEqual([data.kind, data.pubkey, data.identifier], [36787, pk, "01048995-abc"])
  assert.equal(data.relays.length, MAX_HINTS)
  assert.deepEqual(data.relays, ["wss://relay.primal.net", "wss://relay.btcforplebs.com", "wss://a.example.org"])
  assert.equal(songNaddr("nope", []), null)
  assert.equal(songLink(naddr), `https://nostrvault.app/thread/${naddr}`)
})

test("Post about this: 'Title by Artist' then nostr:naddr; no artist, just the title", () => {
  assert.equal(songNoteText({ title: "untitled", artist: " 猫 シ Corp.", naddr: "naddr1x" }), "untitled by 猫 シ Corp.\n\nnostr:naddr1x")
  assert.equal(songNoteText({ title: "untitled", artist: "  ", naddr: "naddr1x" }), "untitled\n\nnostr:naddr1x")
})

test("a post that embeds a song gets one q tag per song, other naddrs left alone", () => {
  const naddr = songNaddr(address, ["wss://relay.primal.net"])
  const tags = songQuoteTags(`hear this nostr:${naddr} and again nostr:${naddr}`)
  assert.deepEqual(tags, [["q", address, "wss://relay.primal.net"]])
  assert.deepEqual(songQuoteTags("no songs here nostr:npub1xyz"), [])
  const built = buildPost({ text: songNoteText({ title: "untitled", artist: "Corp", naddr }), mentions: {}, photos: [], target: null, parent: null })
  assert.ok(built.tags.some(t => t[0] === "q" && t[1] === address), "the composer adds the song's q tag")
})

test("the composer seed: taken once, under any draft text", () => {
  const went = []
  composeWith("  song text ", h => went.push(h))
  assert.deepEqual(went, ["#/compose"])
  assert.equal(takeSeed(), "song text")
  assert.equal(takeSeed(), null, "only once")
  assert.equal(seeded("draft so far\n", "song"), "draft so far\n\nsong")
  assert.equal(seeded("", "song"), "song")
  assert.equal(seeded("kept", null), "kept")
})
