// The page server dials only what it should, reads only so much, and builds only so many pages at once
// (thread-page/relay-gate.js, fetch.js safeRelay, group-page.js relayKey, server.mjs createPages, relay-read.js).
// Fake DNS, fake fetch, fake relays: nothing leaves the machine.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { isPrivateAddress, resolvesPublic } from "../thread-page/relay-gate.js"
import { hintRelays, loadProfile, safeRelay } from "../thread-page/fetch.js"
import { loadGroup, parseGroupTarget, relayKey, NIP11_MAX_BYTES } from "../thread-page/group-page.js"
import { relayRead, MAX_PER_RELAY } from "../thread-page/relay-read.js"

process.env.THREAD_PAGE_NO_LISTEN = "1"
const { createPages, routeOf } = await import("../thread-page/server.mjs")

/** A DNS that answers from `table` (host -> [addresses]) and records what it was asked. */
const fakeDns = table => {
  const asked = []
  const lookup = async host => { asked.push(host); if (!(host in table)) throw new Error("ENOTFOUND"); return table[host].map(address => ({ address, family: address.includes(":") ? 6 : 4 })) }
  return { lookup, asked }
}

test("safeRelay: a trailing dot, a Unicode or mapped spelling of this machine or the local network is refused", () => {
  for (const bad of ["wss://localhost./", "wss://localhost..", "wss://x.localhost.", "wss://nas.local.", "wss://foo.internal.", "wss://box.lan", "wss://[::ffff:127.0.0.1]", "wss://0x7f.1", "wss://１２７.０.０.１", "wss://2130706433"]) {
    assert.equal(safeRelay(bad), null, bad)
  }
  assert.equal(safeRelay("wss://Relay.Example.com./inbox"), "wss://relay.example.com/inbox", "the dot is dropped, the relay kept")
  assert.equal(safeRelay("wss://bücher.example/"), "wss://xn--bcher-kva.example", "a Unicode name in its IDNA form")
})

test("isPrivateAddress: loopback, private, link-local, CGNAT, ULA and v4-mapped forms are private; public is not", () => {
  for (const a of ["127.0.0.1", "10.1.2.3", "172.20.0.1", "192.168.1.1", "169.254.169.254", "100.64.0.1", "0.0.0.0", "::1", "::", "fd00::1", "fe80::1", "::ffff:10.0.0.1", "::ffff:7f00:1", "junk"]) {
    assert.equal(isPrivateAddress(a), true, a)
  }
  for (const a of ["1.1.1.1", "142.250.80.46", "2606:4700::1111"]) assert.equal(isPrivateAddress(a), false, a)
})

test("a hint whose name resolves to a private address is never dialled; a public one is; known relays skip DNS", async () => {
  const { lookup, asked } = fakeDns({ "loopy.example": ["127.0.0.1"], "sneaky.example": ["93.184.216.34", "10.0.0.7"], "relay.example.com": ["93.184.216.34"] })
  assert.equal(await resolvesPublic("nowhere.example", lookup), false, "a name that doesn't resolve is refused")
  const hints = await hintRelays({ relays: ["wss://loopy.example", "wss://sneaky.example", "wss://relay.example.com", "wss://relay.primal.net"] }, lookup)
  assert.deepEqual(hints, ["wss://relay.example.com"], "only the hint whose every address is public")
  asked.length = 0
  assert.deepEqual(await hintRelays({ relays: ["wss://relay.primal.net"] }, lookup), ["wss://relay.primal.net"])
  assert.deepEqual(asked, [], "a known relay isn't looked up")
  const dialled = []
  await loadProfile({ pubkey: "a".repeat(64), relays: ["wss://loopy.example"] }, async relays => { dialled.push(...relays); return [] }, { lookup })
  assert.ok(dialled.length && !dialled.some(u => u.includes("loopy")), "the page read leaves the private-resolving hint out")
})

test("a group relay named only by the link: its 39000 is read only when it resolves public", async () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  const t = { ...parseGroupTarget("rebind.example'pals"), relayPk: pk }
  const asked = []
  const query = async relays => { asked.push(relays); return [] }
  await loadGroup(t, query, { lookup: fakeDns({ "rebind.example": ["192.168.0.10"] }).lookup })
  assert.deepEqual(asked, [], "private answer: no read")
  await loadGroup(t, query, { lookup: fakeDns({ "rebind.example": ["93.184.216.34"] }).lookup })
  assert.deepEqual(asked, [["wss://rebind.example"]])
})

test("NIP-11: only a known group relay is asked; its answer is read up to 64 KB and only when labelled JSON", async () => {
  const KEY = "ab".repeat(32)
  let calls = 0
  const serve = (body, type = "application/nostr+json") => async () => { calls++; return new Response(body, { headers: { "content-type": type } }) }
  assert.equal(await relayKey("wss://relay.stranger.example", serve(JSON.stringify({ self: KEY }))), "", "an unknown relay")
  assert.equal(calls, 0, "isn't fetched at all")
  assert.equal(await relayKey("wss://gang.nostrvault.app", serve(JSON.stringify({ self: KEY }))), KEY)
  assert.equal(await relayKey("wss://gang.nostrvault.app", serve(JSON.stringify({ self: KEY }), "text/html")), "", "not JSON by its type")
  const huge = JSON.stringify({ self: KEY, pad: "x".repeat(NIP11_MAX_BYTES) })
  const stream = new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(huge)); c.close() } })
  assert.equal(await relayKey("wss://gang.nostrvault.app", async () => new Response(stream, { headers: { "content-type": "application/json" } })), "", "over 64 KB: dropped")
})

test("pages: past the in-flight cap a new page is refused (503); the same page joins the running build", async () => {
  let builds = 0, release
  const gate = new Promise(r => { release = r })
  const slow = async code => { builds++; await gate; return { status: 200, html: code, ttl: 60_000 } }
  const pageFor = createPages({ thread: slow, p: slow, g: slow }, { maxInflight: 2 })
  const a = pageFor("thread:a", "a"), b = pageFor("thread:b", "b")
  assert.ok(a && b)
  assert.equal(pageFor("thread:c", "c"), null, "a third address while two build: busy")
  assert.equal(pageFor("thread:a", "a"), a, "the same address joins")
  release()
  await Promise.all([a, b])
  assert.ok(await pageFor("thread:c", "c"), "room again once they finish")
  assert.equal(builds, 3)
})

test("/g/: the invite code isn't part of the page key, so codes don't multiply reads", () => {
  const k1 = routeOf("/g/gang.nostrvault.app'pals", new URLSearchParams("code=aaaa"))
  const k2 = routeOf("/g/gang.nostrvault.app%27pals", new URLSearchParams("code=bbbb"))
  assert.equal(k1.key, k2.key)
  assert.deepEqual([k1.code, k2.code], ["aaaa", "bbbb"], "the page still shows each one's code")
  assert.equal(routeOf("/g/npub1xyz", new URLSearchParams()).missingGroup, "npub1xyz")
})

test("relay read: one relay hands over at most the filter's limit (and never more than MAX_PER_RELAY)", async () => {
  const sk = generateSecretKey()
  const evs = Array.from({ length: 50 }, (_, i) => finalizeEvent({ kind: 1, created_at: i, tags: [], content: String(i) }, sk))
  const flood = n => (url, f, h) => { const t = setTimeout(() => { for (let i = 0; i < n; i++) h.onevent(evs[i % evs.length]); h.oneose() }, 1); return { close: () => clearTimeout(t) } }
  assert.equal((await relayRead(flood(50), ["wss://a"], { kinds: [1], limit: 10 }, { maxWait: 500 })).length, 10)
  assert.equal((await relayRead(flood(MAX_PER_RELAY + 200), ["wss://a"], { kinds: [1] }, { maxWait: 500 })).length, MAX_PER_RELAY)
  assert.equal((await relayRead(flood(50), ["wss://a", "wss://b"], { kinds: [1], limit: 10 }, { maxWait: 500 })).length, 20, "per relay")
})
