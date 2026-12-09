// Web twins of Apple #3234's security lows: one public-relay policy for relays other people name, capped bodies on
// small JSON reads (oEmbed, LNURL, a group relay's NIP-11), and a group's path kept in its id.
import test from "node:test"
import assert from "node:assert/strict"
import { isPublicHost, isPublicRelayUrl } from "../src/net/public-relay.js"
import { isPublicRelay as neverConnectPublic } from "../src/net/never-connect.js"
import { isPublicRelay as pollPublic } from "../src/components/polls.js"
import { reachableHint } from "../src/net/parent-hints.js"
import { SMALL_JSON_BYTES, cappedJson, cappedText } from "../src/net/capped-body.js"
import { fetchOEmbed } from "../src/components/oembed.js"
import { resolvePayTarget } from "../src/net/wallet-send.js"
import { canonicalId, groupRef, parseGroupRef } from "../src/net/group-ref.js"
import { groupShareId } from "../src/net/group-link.js"

const PRIVATE = [
  "wss://localhost", "wss://localhost.", "wss://relay.localhost", "wss://127.0.0.2", "wss://0.0.0.0", "wss://[::1]",
  "wss://[::ffff:127.0.0.1]", "wss://10.0.0.5", "wss://192.168.1.10", "wss://172.20.0.1", "wss://169.254.1.1",
  "wss://100.100.1.1", "wss://[fd00::1]", "wss://[fe80::1]", "wss://nas.local", "wss://nas.local.", "wss://box.lan",
  "wss://router.home.arpa", "wss://svc.internal", "wss://npub1abc.fips", "wss://npub1abc.fips.", "wss://x.onion",
  "wss://intranet", "wss://user:pw@relay.example.com",
  "wss://[ff02::1]", "wss://[2002:c0a8:101::1]", "wss://198.18.0.1",
]

test("public-relay: loopback, LAN, CGNAT, local and mesh names are refused however they are spelled", () => {
  for (const u of PRIVATE) {
    assert.equal(isPublicRelayUrl(u, { plain: true }), false, u)
    assert.equal(neverConnectPublic(u), false, `never-connect ${u}`)
    assert.equal(pollPublic(u), false, `poll ${u}`)
    assert.equal(reachableHint(u), null, `hint ${u}`)
  }
})

test("public-relay: public hosts pass; ws:// only where the caller allows it", () => {
  for (const u of ["wss://relay.primal.net", "wss://relay.example.com/inbox", "wss://8.8.8.8", "wss://[2606:4700::1111]"]) {
    assert.equal(isPublicRelayUrl(u), true, u)
    assert.equal(neverConnectPublic(u), true, u)
  }
  assert.equal(isPublicRelayUrl("ws://relay.example.com"), false)
  assert.equal(isPublicRelayUrl("ws://relay.example.com", { plain: true }), true)
  assert.equal(neverConnectPublic("ws://relay.example.com"), false, "never-connect stays wss only")
  assert.equal(pollPublic("ws://relay.example.com"), true, "polls keep public ws://")
  assert.equal(isPublicRelayUrl(`wss://${"a".repeat(260)}.com`), false, "over-long URL")
  assert.equal(isPublicHost("relay.example.com."), true, "a trailing dot on a public name is the same name")
})

const streamRes = (bytes, headers = {}) => new Response(new Blob([bytes]).stream(), { headers })

test("capped-body: a declared or streamed answer over the cap is null; a small one reads", async () => {
  assert.equal(await cappedText(new Response("x".repeat(10), { headers: { "content-length": String(SMALL_JSON_BYTES + 1) } })), null)
  assert.equal(await cappedText(streamRes(new Uint8Array(SMALL_JSON_BYTES + 1))), null)
  assert.deepEqual(await cappedJson(streamRes(new TextEncoder().encode('{"a":1}'))), { a: 1 })
  assert.equal(await cappedJson(streamRes(new TextEncoder().encode("not json"))), null)
})

const huge = () => new Response(new ReadableStream({
  pull(c) { c.enqueue(new Uint8Array(16 * 1024)) }, // never ends: only a cap stops the read
}), { status: 200, headers: { "content-type": "application/json" } })

test("oEmbed: an endless answer is cut off and the fallback card is shown", async () => {
  const card = await fetchOEmbed("https://www.youtube.com/watch?v=dQw4w9WgXcQ", { fetch: async () => huge() })
  assert.ok(card, "the provider's fallback card")
})

test("wallet LNURL: an endless answer is refused, not buffered", async () => {
  await assert.rejects(resolvePayTarget({ kind: "address", address: "a@pay.example.com" }, async () => huge()), /didn't answer properly/)
})

test("group id keeps the relay path; root relays keep NIP-29 host'id", () => {
  const root = groupRef("wss://groups.example.com", "g1").ref
  const pathed = groupRef("wss://groups.example.com/a", "g1").ref
  assert.equal(canonicalId(root), "groups.example.com'g1")
  assert.equal(canonicalId(pathed), "wss://groups.example.com/a'g1")
  assert.notEqual(canonicalId(root), canonicalId(pathed))
  assert.equal(groupShareId(pathed), canonicalId(pathed))
  assert.deepEqual(parseGroupRef(canonicalId(pathed)).ref, pathed, "the pathed id pastes back to the same group")
})
