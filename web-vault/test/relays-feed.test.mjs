// The Relays feed (Logen 2026-12-08, RESEARCH/NV_RELAYS_FEED_PLAN_2026_12_08.md): the picked relays, kept per account on
// this browser; the feed reads only them, through your web of trust; a post from it goes only to them.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { finalizeEvent, generateSecretKey, getPublicKey, verifyEvent } from "nostr-tools/pure"
import { MAX_RELAYS, relaysFeedUrl, cleanRelays, loadRelaysFeed, saveRelaysFeed, yourRelays, relaysLabel, composeHrefFor, composeRelays, addressRelays,
  setComposeRelays, composeRelaysNow, onComposeRelays, withRelays } from "../src/net/relays-feed.js"
import { feedRelays, feedFilter, feedKey, trustScoped, liveFilters, liveKeeps, fetchStrangerFeed, FEED_ORDER } from "../src/net/feeds.js"
import { composeType } from "../src/screens/compose/compose-types.js"
import { pool } from "../src/net/pool.js"
import { publishKind, sameUnsent } from "../src/net/sync.js"
import { POLL_KIND } from "../src/components/polls.js"
import { markPickedOnly, PICKED_ONLY_TAG, publishOnly, republishOnly } from "../src/net/publish-only.js"

const memStorage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), keys: () => [...m.keys()] } }
const ME = "a".repeat(64), OTHER = "b".repeat(64)
const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("a pasted relay: wss:// added, host lowercased, trailing slash and fragment gone; ws:// only on this machine or .local", () => {
  assert.equal(relaysFeedUrl("Relay.Example.COM/"), "wss://relay.example.com")
  assert.equal(relaysFeedUrl(" wss://relay.example.com/nostr/#x "), "wss://relay.example.com/nostr")
  assert.equal(relaysFeedUrl("ws://localhost:7788"), "ws://localhost:7788")
  assert.equal(relaysFeedUrl("ws://box.local"), "ws://box.local")
  for (const bad of ["", "not a relay", "https://relay.example.com", "ws://relay.example.com", "wss://user:pw@relay.example.com", "wss://"]) assert.equal(relaysFeedUrl(bad), null, bad)
  assert.deepEqual(cleanRelays(["wss://a.com", "a.com/", "junk here", "wss://b.com"], 10), ["wss://a.com", "wss://b.com"])
})

test("kept per account on this browser, at most 10 picked; clearing both lists removes the account's entry", () => {
  const s = memStorage()
  assert.deepEqual(loadRelaysFeed(ME, s), { selected: [], extra: [] })
  const many = Array.from({ length: 14 }, (_, i) => `wss://r${i}.example.com`)
  saveRelaysFeed(ME, { selected: many, extra: ["paste.example.com"] }, s)
  assert.equal(loadRelaysFeed(ME, s).selected.length, MAX_RELAYS)
  assert.deepEqual(loadRelaysFeed(ME, s).extra, ["wss://paste.example.com"])
  assert.deepEqual(loadRelaysFeed(OTHER, s), { selected: [], extra: [] }, "another account on this browser has its own set")
  saveRelaysFeed(OTHER, { selected: ["wss://o.example.com"] }, s)
  assert.deepEqual(loadRelaysFeed(ME, s).selected.slice(0, 1), ["wss://r0.example.com"])
  saveRelaysFeed(ME, { selected: [], extra: [] }, s)
  assert.deepEqual(Object.keys(JSON.parse(s.getItem("nv-relays-feed"))), [OTHER])
  saveRelaysFeed(OTHER, {}, s)
  assert.equal(s.getItem("nv-relays-feed"), null)
  s.setItem("nv-relays-feed", "{junk")
  assert.deepEqual(loadRelaysFeed(ME, s), { selected: [], extra: [] })
  assert.deepEqual(withRelays({ mode: "relays" }, ME, s), { mode: "relays", relays: [] })
  assert.deepEqual(withRelays({ mode: "global" }, ME, s), { mode: "global" })
})

test("Your relays: the 10002's read and write relays once each with their marks, not this machine's own", () => {
  const rows = yourRelays({ relays: { read: ["wss://a.com", "wss://b.com/", "ws://localhost:3355"], write: ["wss://b.com", "wss://c.com"] } })
  assert.deepEqual(rows, [
    { url: "wss://a.com", read: true, write: false },
    { url: "wss://b.com", read: true, write: true },
    { url: "wss://c.com", read: false, write: true },
  ])
  assert.equal(relaysLabel(["wss://relay.primal.net"]), "relay.primal.net")
  assert.equal(relaysLabel(["wss://box.example.com/inbox"]), "box.example.com/inbox", "a Haven's /inbox is named apart from its /")
  assert.equal(relaysLabel(["wss://a.com", "wss://b.com", "wss://c.com"]), "3 relays")
})

test("the feed reads exactly the picked relays (none picked: none), all the feed's kinds, through the web of trust", () => {
  assert.ok(FEED_ORDER.indexOf("relays") === FEED_ORDER.indexOf("media") + 1, "where diVines was")
  const c = { mode: "relays", relays: ["wss://a.com", "wss://b.com"] }
  assert.deepEqual(feedRelays(c, ["wss://mine.com"]), ["wss://a.com", "wss://b.com"])
  assert.deepEqual(feedRelays({ mode: "relays" }, ["wss://mine.com"]), [], "never falls back to your read relays")
  assert.ok(feedFilter(c).kinds.includes(1))
  assert.equal(trustScoped(c), true, "Logen 2026-12-08: filtered by your web of trust")
  assert.deepEqual(liveFilters(c, { trust: null }), [])
  assert.ok(liveFilters(c, { trust: new Set([ME]) }).length > 0)
  assert.equal(liveKeeps(c, { kind: 1, pubkey: OTHER, tags: [] }, { trust: new Set([ME]) }), false)
  assert.equal(feedKey(c), feedKey({ mode: "relays", relays: ["wss://b.com", "wss://a.com"] }))
  assert.notEqual(feedKey(c), feedKey({ mode: "relays", relays: ["wss://a.com"] }))
})

test("a page asks only the picked relays and keeps only your web's notes; no web, nothing", async () => {
  const c = { mode: "relays", relays: ["wss://a.com", "wss://b.com"] }
  const asked = []
  const query = async (relays, f) => { asked.push(relays); return [{ id: "1", kind: 1, pubkey: ME, created_at: 2, tags: [] }, { id: "2", kind: 1, pubkey: OTHER, created_at: 3, tags: [] }] }
  const got = await fetchStrangerFeed(c, ["wss://mine.com"], { trust: new Set([ME]), query })
  assert.ok(asked.length && asked.every(r => JSON.stringify(r) === JSON.stringify(["wss://a.com", "wss://b.com"])))
  assert.deepEqual(got.map(n => n.id), ["1"])
  assert.deepEqual(await fetchStrangerFeed(c, ["wss://mine.com"], { trust: null, query }), [])
})

test("W1: a crafted #/compose?relays= link can't pick where a note goes: only relays this account picked", () => {
  const store = memStorage()
  saveRelaysFeed(ME, { selected: ["wss://a.com", "wss://b.com"] }, store)
  // Not picked at all: the post goes the usual way (null), never only to the link's relay.
  assert.equal(composeRelays("#/compose?relays=wss://evil.example", ME, store), null)
  // Mixed: only the picked ones survive, in the address's order.
  assert.deepEqual(composeRelays("#/compose?relays=wss://evil.example,wss://b.com", ME, store), ["wss://b.com"])
  // Another account's picks don't count, and no account means no relays-only send.
  assert.equal(composeRelays("#/compose?relays=wss://a.com", OTHER, store), null)
  assert.equal(composeRelays("#/compose?relays=wss://a.com", undefined, store), null)
  assert.equal(composeRelays("#/compose?relays=wss://a.com", ME, memStorage()), null)
  // Every sender passes the signed-in account.
  assert.match(src("screens/ComposeScreen.jsx"), /composeRelays\(undefined, ctx\.session\.pubkey\)/)
  assert.doesNotMatch(src("screens/compose/PollCompose.jsx"), /composeRelays\(\)/)
  assert.match(src("screens/compose/PollCompose.jsx"), /const onlyTo = composeRelays\(undefined, ctx\.session\.pubkey\)/)
})

test("W2: a Relays-feed address must be a public host; this machine and .local only on purpose; no ?query", () => {
  for (const bad of ["wss://192.168.1.5", "wss://10.0.0.2:7777", "wss://172.20.1.1", "wss://169.254.3.3", "wss://100.100.1.1",
    "wss://[fd12::1]", "wss://[fe80::1]", "wss://[::ffff:192.168.1.1]", "wss://npub1abc.fips", "wss://abc.onion", "wss://nas.lan",
    "wss://relay.example.com/?x=1", "wss://relay.example.com/nostr?token=abc", "relay.example.com?x"])
    assert.equal(relaysFeedUrl(bad), null, bad)
  assert.equal(relaysFeedUrl("wss://relay.example.com/nostr"), "wss://relay.example.com/nostr")
  assert.equal(relaysFeedUrl("wss://[2606:4700::1]"), "wss://[2606:4700::1]")
  // The deliberate exceptions: your own machine's relay and a box on your desk.
  assert.equal(relaysFeedUrl("ws://127.0.0.1:4869"), "ws://127.0.0.1:4869")
  assert.equal(relaysFeedUrl("wss://localhost:7788"), "wss://localhost:7788")
  assert.equal(relaysFeedUrl("ws://[::1]:7788"), "ws://[::1]:7788")
  assert.equal(relaysFeedUrl("wss://box.local"), "wss://box.local")
  // A link naming LAN, mesh or Tor relays gets nothing through, picked or not.
  const store = memStorage(); saveRelaysFeed(ME, { selected: ["wss://192.168.1.5", "wss://x.fips"] }, store)
  assert.deepEqual(loadRelaysFeed(ME, store).selected, [])
  assert.equal(composeRelays("#/compose?relays=wss://192.168.1.5,wss://x.fips,wss://x.onion", ME, store), null)
})

test("Compose's address carries the relays for a note and a poll only; Compose reads them back", () => {
  const r = ["wss://a.com", "wss://b.com"]
  assert.equal(composeHrefFor("note", r), "#/compose?relays=wss://a.com,wss://b.com")
  assert.equal(composeHrefFor("poll", r), "#/compose?type=poll&relays=wss://a.com,wss://b.com")
  assert.equal(composeHrefFor("article", r), "#/compose?type=article")
  assert.equal(composeHrefFor("note", null), "#/compose")
  const store = memStorage(); saveRelaysFeed(ME, { selected: r }, store)
  assert.deepEqual(composeRelays(composeHrefFor("poll", r), ME, store), r)
  assert.deepEqual(addressRelays(composeHrefFor("poll", r)), r)
  assert.equal(composeType(composeHrefFor("poll", r)), "poll")
  assert.equal(composeType(composeHrefFor("note", r)), "note")
  assert.equal(composeRelays("#/compose", ME, store), null)
  assert.equal(composeRelays("#/compose?relays=junk,https://x.com", ME, store), null)
  assert.equal(composeRelays("#/feed?relays=wss://a.com", ME, store), null)
  const seen = []
  const off = onComposeRelays(u => seen.push(u))
  setComposeRelays(r); setComposeRelays(r); setComposeRelays(null)
  off()
  assert.deepEqual(seen, [r, null])
  assert.equal(composeRelaysNow(), null)
})

test("publishOnly sends to exactly the picked relays: no vault copy, no fallback relays, no inbox copies", async () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  const signer = { signEvent: async t => finalizeEvent(t, sk) }
  const vault = { outbox: { event: () => { throw new Error("must not keep a copy") } } }
  const sentTo = []
  const publish = (urls, ev) => { sentTo.push([...urls]); return urls.map(u => (u.includes("b.com") ? Promise.reject(new Error("blocked")) : Promise.resolve("ok"))) }
  const got = await publishOnly(vault, signer, pk, 1, "hello", ["wss://a.com", "b.com/", "nonsense here"], [], { publish })
  assert.deepEqual(sentTo, [["wss://a.com", "wss://b.com"]])
  assert.equal(got.event.kind, 1)
  assert.deepEqual(got.relays.map(r => [r.url, r.ok, r.local]), [["wss://a.com", true, false], ["wss://b.com", false, false]])
  assert.deepEqual(await got.inbox, [])
  const again = await republishOnly(got.event, ["wss://c.com"], { publish })
  assert.deepEqual(sentTo.at(-1), ["wss://c.com"])
  assert.equal(again.event.id, got.event.id)
  let signed = false
  await assert.rejects(publishOnly(vault, { signEvent: async t => { signed = true; return finalizeEvent(t, sk) } }, pk, 1, "x", ["junk"], [], { publish }))
  assert.equal(signed, false, "nothing is signed with no relay to send to")
  assert.doesNotMatch(src("net/publish-only.js"), /sendToInboxes|publishRelays|RECOMMENDED_RELAYS|outbox\.event/)
})

test("a note and a poll for the picked relays carry the mark the vaults go by; an ordinary post doesn't", async t => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  const signer = { signEvent: async t => finalizeEvent(t, sk) }
  const marks = ev => ev.tags.filter(t => t[0] === "nostr-vault")
  const publish = urls => urls.map(() => Promise.resolve("ok"))
  for (const [kind, tags] of [[1, [["t", "x"]]], [POLL_KIND, [["option", "1", "yes"], ["relay", "wss://a.com"]]]]) {
    const { event } = await publishOnly({}, signer, pk, kind, "hello", ["wss://a.com"], tags, { publish })
    assert.deepEqual(marks(event), [["nostr-vault", "picked-relays-only"]], `kind ${kind}`)
    assert.ok(verifyEvent(event), "signed with the mark in it")
    for (const [name, value] of tags) assert.ok(event.tags.some(x => x[0] === name && x[1] === value))
  }
  assert.deepEqual(markPickedOnly([[...PICKED_ONLY_TAG]]), [["nostr-vault", "picked-relays-only"]], "never twice")

  t.mock.method(pool, "publish", publish) // publishKind has no stub of its own: nothing leaves this test
  const vault = { outbox: { event: async () => ({ ok: true, message: "" }), query: async () => [] } }
  for (const kind of [1, POLL_KIND]) {
    const { event } = await publishKind(vault, signer, pk, kind, "hello", [], [["t", "x"]])
    assert.deepEqual(marks(event), [], `ordinary kind ${kind}`)
  }
})

test("Post again after no relay took it sends the same marked note, and never crosses between marked and ordinary", async () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  const signer = { signEvent: async t => finalizeEvent(t, sk) }
  const publish = urls => urls.map(() => Promise.reject(new Error("offline")))
  const tags = [["t", "x"]]
  const { event } = await publishOnly({}, signer, pk, 1, "hello", ["wss://a.com"], tags, { publish })
  assert.ok(sameUnsent(event, { content: "hello", tags: markPickedOnly(tags) }))
  assert.ok(!sameUnsent(event, { content: "hello", tags }), "a marked note isn't sent again as an ordinary one")
  const ordinary = finalizeEvent({ kind: 1, created_at: 1, tags, content: "hello" }, sk)
  assert.ok(!sameUnsent(ordinary, { content: "hello", tags: markPickedOnly(tags) }), "nor an unmarked one to the picked relays")
  assert.match(src("screens/ComposeScreen.jsx"), /sameUnsent\(unsent\.current, \{ content, tags: onlyTo \? markPickedOnly\(tags\) : tags \}\)/)
})

test("the Post buttons and the composers are wired to the Relays feed", () => {
  assert.match(src("screens/FeedScreen.jsx"), /setComposeRelays\(choice\.mode === "relays" \? choice\.relays : null\)/)
  assert.match(src("components/TabBar.jsx"), /composeHrefFor\("note", useComposeRelays\(\)\)/)
  assert.match(src("components/PostFan.jsx"), /fanKindsFor\(composeRelaysNow\(\)\)/)
  assert.match(src("screens/ComposeScreen.jsx"), /onlyTo \? await \(again \? republishOnly\(again, onlyTo\) : publishOnly\(/)
  assert.match(src("screens/compose/PollCompose.jsx"), /onlyTo \? await publishOnly\(/)
  assert.match(src("components/RelayPicker.jsx"), /onSubmit=\{add\} noValidate/, "a junk paste must reach our message, not the browser's url check")
})
