// W-O2 (outbox model): a reply, like, repost, quote or vote also goes to the inbox relays of the people it tags.
// Throwaway keys, stubbed relays and a stubbed pool: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { publishKind, republish } from "../src/net/sync.js"
import { deletionTemplate, publishAction, reactionTemplate, replyTags, unlike } from "../src/net/actions.js"
import {
  INBOX_PEOPLE_PER_POST, INBOX_LIST_KEEP_MS, INBOX_MISS_KEEP_MS, forgetInboxLists, inboxListsFor, inboxTargets, inboxesOf,
  deletionPeople, sendToInboxes, taggedPeople,
} from "../src/net/inbox-targets.js"

const now = Math.floor(Date.now() / 1000)
const me = generateSecretKey(), alice = generateSecretKey(), bob = generateSecretKey(), carol = generateSecretKey()
const pk = sk => getPublicKey(sk)
const relayList = (sk, tags, at = now) => finalizeEvent({ kind: 10002, created_at: at, tags, content: "" }, sk)
const note = (sk, tags = [], kind = 1) => finalizeEvent({ kind, created_at: now, tags, content: "hi" }, sk)

test("every tagged person, once each, in order, never the author, at most 12", () => {
  const ev = note(me, [["p", pk(alice)], ["p", pk(me)], ["p", pk(bob)], ["p", pk(alice)], ["p", "nothex"], ["p", pk(carol).toUpperCase()]])
  assert.deepEqual(taggedPeople(ev), [pk(alice), pk(bob), pk(carol)])
  const many = Array.from({ length: 20 }, () => ["p", pk(generateSecretKey())])
  assert.equal(taggedPeople(note(me, many)).length, INBOX_PEOPLE_PER_POST)
})

test("only replies, reposts, likes, votes, polls and comments are delivered; lists, profiles and deletions never", () => {
  for (const k of [1, 6, 7, 16, 1018, 1068, 1111]) assert.equal(taggedPeople(note(me, [["p", pk(alice)]], k)).length, 1, `kind ${k}`)
  for (const k of [0, 3, 5, 10000, 10002, 30023, 14, 1059]) assert.deepEqual(taggedPeople(note(me, [["p", pk(alice)]], k)), [], `kind ${k}`)
})

test("inboxes are the read relays (no marker or read), public wss only, dead hosts out, at most 3", () => {
  const ev = relayList(alice, [
    ["r", "wss://out.example.com", "write"], ["r", "wss://in1.example.com/"], ["r", "wss://IN1.example.com"],
    ["r", "ws://plain.example.com"], ["r", "wss://127.0.0.1:4869"], ["r", "wss://192.168.1.5"], ["r", "wss://x.onion"],
    ["r", "wss://nos.lol", "read"], ["r", "wss://in2.example.com", "read"], ["r", "wss://in3.example.com"], ["r", "wss://in4.example.com"],
  ])
  assert.deepEqual(inboxesOf(ev), ["wss://in1.example.com", "wss://in2.example.com", "wss://in3.example.com"])
})

test("targets skip relays the post already went to and group people sharing an inbox", () => {
  const ev = note(me, [["p", pk(alice)], ["p", pk(bob)], ["p", pk(carol)]])
  const lists = new Map([[pk(alice), ["wss://shared.example.com", "wss://a.example.com"]], [pk(bob), ["wss://shared.example.com", "wss://MINE.example.com"]]])
  assert.deepEqual(inboxTargets(ev, lists, ["wss://mine.example.com/"]), [
    { url: "wss://shared.example.com", people: [pk(alice), pk(bob)] },
    { url: "wss://a.example.com", people: [pk(alice)] },
  ])
})

test("lists: one bounded ask to the relay directory for everyone not held; unknown people are left out", async () => {
  forgetInboxLists()
  const asked = []
  const query = async (relays, filter, opts) => {
    asked.push({ relays, filter, opts })
    return [relayList(alice, [["r", "wss://a.example.com"]]), relayList(bob, [["r", "wss://b.example.com", "read"]])]
  }
  const got = await inboxListsFor([pk(alice), pk(bob), pk(carol)], { relays: ["wss://mine.example.com", "ws://127.0.0.1:7777"], query, wait: 3000 })
  assert.deepEqual(Object.fromEntries(got), { [pk(alice)]: ["wss://a.example.com"], [pk(bob)]: ["wss://b.example.com"] })
  assert.equal(asked.length, 1)
  assert.deepEqual(asked[0].filter.authors, [pk(alice), pk(bob), pk(carol)].sort())
  assert.deepEqual(asked[0].filter.kinds, [10002, 10050], "the DM inbox comes along: one ask for both lists")
  assert.ok(asked[0].relays.includes("wss://purplepag.es") && asked[0].relays.includes("wss://mine.example.com"))
  assert.ok(!asked[0].relays.includes("ws://127.0.0.1:7777"), "never a loopback relay")
  await inboxListsFor([pk(alice), pk(bob), pk(carol)], { query, wait: 3000 })
  assert.equal(asked.length, 1, "held: nobody asked again (carol: no list, kept the hour)")
})

test("lists are kept 24 h, then served while asked again behind; a miss 10 min; a newer list wins", async () => {
  forgetInboxLists()
  let asks = 0, version = 1
  const query = async () => { asks++; return [relayList(alice, [["r", `wss://v${version}.example.com`]], now + version)] }
  const t0 = 1_000_000_000_000
  await inboxListsFor([pk(alice)], { query, now: t0 })
  version = 2
  assert.deepEqual((await inboxListsFor([pk(alice)], { query, now: t0 + INBOX_LIST_KEEP_MS - 1 })).get(pk(alice)), ["wss://v1.example.com"])
  assert.equal(asks, 1)
  assert.deepEqual((await inboxListsFor([pk(alice)], { query, now: t0 + INBOX_LIST_KEEP_MS })).get(pk(alice)), ["wss://v1.example.com"], "stale: served at once")
  await new Promise(r => setTimeout(r, 150))
  assert.equal(asks, 2, "and asked again behind it")
  assert.deepEqual((await inboxListsFor([pk(alice)], { query, now: t0 + INBOX_LIST_KEEP_MS + 1 })).get(pk(alice)), ["wss://v2.example.com"])

  forgetInboxLists(); asks = 0
  const none = async () => { asks++; return [] }
  assert.equal((await inboxListsFor([pk(bob)], { query: none, now: t0 })).size, 0)
  await inboxListsFor([pk(bob)], { query: none, now: t0 + INBOX_MISS_KEEP_MS - 1 })
  assert.equal(asks, 1, "a miss isn't asked again at once")
  await inboxListsFor([pk(bob)], { query: none, now: t0 + INBOX_MISS_KEEP_MS })
  assert.equal(asks, 2)
})

test("sendToInboxes sends one copy per inbox relay and never throws", async () => {
  const ev = note(me, [["p", pk(alice)], ["p", pk(bob)]])
  const lookup = async () => new Map([[pk(alice), ["wss://a.example.com"]], [pk(bob), ["wss://b.example.com"]]])
  const sent = []
  const publish = (urls, e) => { sent.push({ urls, e }); return urls.map(u => (u.includes("b.") ? Promise.reject(new Error("blocked")) : Promise.resolve(""))) }
  const r = await sendToInboxes(ev, { lookup, publish, sentTo: ["wss://mine.example.com"] })
  assert.deepEqual(sent, [{ urls: ["wss://a.example.com", "wss://b.example.com"], e: ev }])
  assert.deepEqual(r.map(x => [x.url, x.ok]), [["wss://a.example.com", true], ["wss://b.example.com", false]])
  assert.deepEqual(await sendToInboxes(ev, { lookup: async () => { throw new Error("x") }, publish }), [])
  assert.deepEqual(await sendToInboxes(note(me, []), { lookup, publish }), [])
})

// The publish paths, with a stubbed pool: own relays first, then the tagged people's inboxes.
function stubPool(t, lists) {
  forgetInboxLists()
  const sent = []
  t.mock.method(pool, "publish", (urls, ev) => { sent.push({ urls, ev }); return urls.map(() => Promise.resolve("")) })
  t.mock.method(pool, "querySync", async (relays, filter) => lists.filter(e => filter.authors.includes(e.pubkey)))
  globalThis.location = { hostname: "vault.example.com", hash: "" }
  t.after(() => { delete globalThis.location })
  return sent
}
const vaultKeeping = () => ({ outbox: { event: async () => ({ ok: true, message: "" }), query: async () => [] }, feed: { query: async () => [] } })

test("a reply reaches EVERY tagged person's inbox, not only the first (the Apple/Android bug)", async t => {
  const sent = stubPool(t, [relayList(alice, [["r", "wss://alice-in.example.com", "read"]]), relayList(bob, [["r", "wss://bob-in.example.com"]])])
  const parent = note(alice, [["p", pk(bob)]])
  const r = await publishKind(vaultKeeping(), { signEvent: async tpl => finalizeEvent(tpl, me) }, pk(me), 1, "re", ["wss://mine.example.com"], replyTags(parent))
  assert.deepEqual(sent[0].urls, ["wss://mine.example.com"], "own relays first, untouched")
  const inbox = await r.inbox
  assert.deepEqual(inbox.map(x => x.url).sort(), ["wss://alice-in.example.com", "wss://bob-in.example.com"])
  assert.equal(sent.length, 2)
  assert.equal(sent[1].ev.id, r.event.id)
  assert.equal(r.relays.length, 1, "inbox copies aren't counted as your relays")
})

test("a like reaches the author's inbox; an inbox that's also your relay isn't sent twice", async t => {
  const sent = stubPool(t, [relayList(alice, [["r", "wss://mine.example.com"], ["r", "wss://alice-in.example.com"]])])
  const ctx = { session: { pubkey: pk(me) }, signer: { signEvent: async tpl => finalizeEvent(tpl, me) }, account: { relays: { read: ["wss://mine.example.com"], write: ["wss://mine.example.com"] } }, vault: vaultKeeping() }
  const r = await publishAction(ctx, reactionTemplate(note(alice)))
  const inbox = await r.inbox
  assert.deepEqual(inbox.map(x => x.url), ["wss://alice-in.example.com"])
  assert.deepEqual(sent.map(s => s.urls), [["wss://mine.example.com"], ["wss://alice-in.example.com"]])
})

test("a retry of an unsent note goes to the inboxes too", async t => {
  const sent = stubPool(t, [relayList(alice, [["r", "wss://alice-in.example.com"]])])
  const ev = note(me, [["p", pk(alice)]])
  const r = await republish(ev, ["wss://mine.example.com"])
  assert.deepEqual((await r.inbox).map(x => x.url), ["wss://alice-in.example.com"])
  assert.equal(sent.length, 2)
})

test("a note that tags nobody sends nothing extra and asks for no list", async t => {
  const sent = stubPool(t, [])
  let asked = 0
  t.mock.method(pool, "querySync", async () => { asked++; return [] })
  const r = await publishKind(vaultKeeping(), { signEvent: async tpl => finalizeEvent(tpl, me) }, pk(me), 1, "solo", ["wss://mine.example.com"], [])
  assert.deepEqual(await r.inbox, [])
  assert.equal(sent.length, 1)
  assert.equal(asked, 0)
})

// Tron's #2762 read: a deletion follows the copies, an unsent note sends none, a private-only account sends none.
const ctxFor = vault => ({ session: { pubkey: pk(me) }, signer: { signEvent: async tpl => finalizeEvent(tpl, me) }, account: { relays: { read: ["wss://mine.example.com"], write: ["wss://mine.example.com"] } }, vault })

test("an Unlike reaches the same inboxes as the like did", async t => {
  const sent = stubPool(t, [relayList(alice, [["r", "wss://alice-in.example.com"]])])
  const target = note(alice)
  const liked = await publishAction(ctxFor(vaultKeeping()), reactionTemplate(target))
  const likeUrls = (await liked.inbox).map(x => x.url)
  assert.deepEqual(likeUrls, ["wss://alice-in.example.com"])
  // Taken back in a fresh session (the like only on the relays): unlike looks it up, then deletes it.
  t.mock.method(pool, "querySync", async (relays, filter) => (filter.kinds.includes(7) ? [liked.event] : [relayList(alice, [["r", "wss://alice-in.example.com"]])]))
  forgetInboxLists()
  sent.length = 0
  await unlike(ctxFor(vaultKeeping()), target)
  await new Promise(r => setTimeout(r, 250)) // the directory gathers asks for 100 ms
  const del = sent.filter(s => s.ev.kind === 5)
  assert.deepEqual(del.map(s => s.urls), [["wss://mine.example.com"], likeUrls], "own relays, then the like's inboxes")
  assert.deepEqual(del[1].ev.tags.find(t => t[0] === "e")[1], liked.event.id)
})

test("a deleted reply's kind 5 reaches every inbox the reply went to, found from Haven's outbox copy", async t => {
  const sent = stubPool(t, [relayList(alice, [["r", "wss://alice-in.example.com"]]), relayList(bob, [["r", "wss://bob-in.example.com"]])])
  const reply = note(me, replyTags(note(alice, [["p", pk(bob)]])))
  const vault = { ...vaultKeeping(), outbox: { event: async () => ({ ok: true }), query: async f => (f.ids?.includes(reply.id) ? [reply] : []) } }
  const r = await publishAction(ctxFor(vault), deletionTemplate(reply.id, 1))
  assert.deepEqual((await r.inbox).map(x => x.url).sort(), ["wss://alice-in.example.com", "wss://bob-in.example.com"])
  assert.equal(sent.at(-1).ev.kind, 5)
  // Someone else's event under the same id, or an id the kind 5 doesn't name, reaches no one.
  assert.deepEqual(deletionPeople(finalizeEvent(deletionTemplate(reply.id, 1), me), [note(alice, [["p", pk(bob)]])]), [])
  assert.deepEqual(deletionPeople(finalizeEvent(deletionTemplate("ab".repeat(32), 1), me), [reply]), [])
})

test("a note none of your relays took sends no inbox copy (Compose still shows it as unsent)", async t => {
  const sent = stubPool(t, [relayList(alice, [["r", "wss://alice-in.example.com"]])])
  t.mock.method(pool, "publish", (urls, ev) => { sent.push({ urls, ev }); return urls.map(() => Promise.reject(new Error("blocked"))) })
  const r = await publishKind(vaultKeeping(), { signEvent: async tpl => finalizeEvent(tpl, me) }, pk(me), 1, "re", ["wss://mine.example.com"], [["p", pk(alice)]])
  assert.deepEqual(await r.inbox, [])
  assert.equal(sent.length, 1)
  const again = await republish(r.event, ["wss://mine.example.com"])
  assert.deepEqual(await again.inbox, [])
  assert.equal(sent.length, 2, "the retry went to your relay only")
})

test("an account that writes only to private relays sends no copy to public inboxes", async t => {
  const sent = stubPool(t, [relayList(alice, [["r", "wss://alice-in.example.com"]])])
  const r = await publishKind(vaultKeeping(), { signEvent: async tpl => finalizeEvent(tpl, me) }, pk(me), 1, "re", ["ws://192.168.1.5:4869", "wss://x.onion"], [["p", pk(alice)]])
  assert.ok(r.relays.some(x => x.ok), "your private relays took it")
  assert.deepEqual(await r.inbox, [])
  assert.ok(sent.every(s => !s.urls.includes("wss://alice-in.example.com")))
})
