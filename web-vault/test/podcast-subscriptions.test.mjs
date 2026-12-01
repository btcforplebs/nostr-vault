// Audio plan B6 (web): the private kind 10054 subscription list and its store. Twin of Android
// PodcastSubscriptionTest.kt / iPhone PodcastSubscriptionTests.swift, plus the store's write rules.
import { test } from "node:test"
import assert from "node:assert/strict"
import {
  editList, feedKey, feedSub, hasSub, isShared, privateTagsOf, publicTagsOf, readList, showSub, subFromTag, subscriptionFeedUrl,
} from "../src/readers/podcasts/podcast-subscriptions.js"
import { change, forgetSubscriptions, loadSubscriptions, subscriptionsState } from "../src/readers/podcasts/podcast-subscription-store.js"

const show = "a".repeat(64)

test("pasted links: feed:, itpc:, pcast: and podcast: become https; others need http(s) and a host", () => {
  assert.equal(subscriptionFeedUrl(" feed://example.com/rss "), "https://example.com/rss")
  assert.equal(subscriptionFeedUrl("itpc://example.com/rss"), "https://example.com/rss")
  assert.equal(subscriptionFeedUrl("feed:https://example.com/rss"), "https://example.com/rss")
  assert.equal(subscriptionFeedUrl("PODCAST://example.com/x.xml"), "https://example.com/x.xml")
  assert.equal(subscriptionFeedUrl("javascript:alert(1)"), null)
  assert.equal(subscriptionFeedUrl("example.com/rss"), null)
})

test("one feed spelled two ways is one subscription; the path keeps its case", () => {
  assert.equal(feedKey("HTTPS://Example.COM/Show/RSS/"), "https://example.com/Show/RSS")
  assert.notEqual(feedKey("https://example.com/a"), feedKey("https://example.com/A"))
  const list = readList([["url", "https://Example.com/rss"], ["url", "https://example.com/rss/"]], null)
  assert.equal(list.publicItems.length, 1)
})

test("read: url and p items public and private, unknown tags kept where they were, repeats once", () => {
  const list = readList([["d", "x"], ["url", "https://a.example/rss"], ["p", show], ["p", "nope"]], [["url", "https://b.example/rss"], ["p", show], ["note", "hi"]])
  assert.deepEqual(list.publicItems, [feedSub("https://a.example/rss"), showSub(show)])
  assert.deepEqual(list.privateItems, [feedSub("https://b.example/rss")])
  assert.deepEqual(list.otherPublic, [["d", "x"], ["p", "nope"]])
  assert.deepEqual(list.otherPrivate, [["note", "hi"]])
  assert.equal(subFromTag(["e", "x"]), null)
})

test("the private part must be a tag array; anything else is unreadable (null), empty is none", () => {
  assert.deepEqual(privateTagsOf(""), [])
  assert.deepEqual(privateTagsOf('[["url","https://x/rss"]]'), [["url", "https://x/rss"]])
  assert.equal(privateTagsOf("{}"), null)
  assert.equal(privateTagsOf('[["url", 5]]'), null)
  assert.equal(privateTagsOf("not json"), null)
})

test("Share my shows: any public item is on, any private item off, an empty list keeps this browser's choice", () => {
  assert.equal(isShared(readList([["url", "https://a/rss"]], []), false), true)
  assert.equal(isShared(readList([], [["url", "https://a/rss"]]), true), false)
  assert.equal(isShared(readList([], []), true), true)
})

test("edits: add goes private by default, public when shared; share moves everything; no-op keeps the ciphertext", () => {
  const a = editList([], [], { add: feedSub("https://a/rss") }, false)
  assert.deepEqual(a.list.privateItems, [feedSub("https://a/rss")])
  assert.equal(a.keepContent, false)
  const b = editList([["url", "https://a/rss"]], [], { add: feedSub("https://b/rss") }, false)
  assert.deepEqual(publicTagsOf(b.list), [["url", "https://a/rss"], ["url", "https://b/rss"]], "a shared list adds in public")
  assert.equal(b.keepContent, true)
  const on = editList([["d", "x"]], [["url", "https://a/rss"], ["k", "v"]], { share: true }, false)
  assert.deepEqual(publicTagsOf(on.list), [["d", "x"], ["url", "https://a/rss"]])
  assert.deepEqual(on.list.otherPrivate, [["k", "v"]], "unknown private tags stay private")
  const off = editList(publicTagsOf(on.list), [["k", "v"]], { share: false }, true)
  assert.deepEqual(off.list.privateItems, [feedSub("https://a/rss")])
  const same = editList([], [["url", "https://a/rss"]], { add: feedSub("https://A/rss/") }, false)
  assert.equal(same.keepContent, true)
  assert.ok(hasSub(same.list, feedSub("https://a/rss")))
})

// ---- The store, with a fake signer that "encrypts" by prefixing.

const me = "b".repeat(64)
const fakeCtx = ({ readOnly = false, decryptOk = true } = {}) => ({
  session: { pubkey: me, method: "local" },
  signer: readOnly ? { readOnly: true } : {
    crypto: {
      encrypt: async (_pk, t) => `sealed:${t}`,
      decrypt: async (_pk, c) => { if (!decryptOk || !c.startsWith("sealed:")) throw new Error("no"); return c.slice(7) },
    },
  },
})
const listEvent = (tags, content = "", at = 100) => ({ id: `e${at}`, pubkey: me, kind: 10054, created_at: at, tags, content })

test("a subscribe goes out private: the show is only in the encrypted content", async () => {
  forgetSubscriptions()
  const ctx = fakeCtx()
  const sent = []
  const latest = async () => ({ event: null, checked: true })
  const publish = async (_ctx, kind, tags, opts) => { sent.push({ kind, tags, content: opts.content }); return { event: listEvent(tags, opts.content, 200) } }
  await loadSubscriptions(ctx, { latest })
  await change(ctx, { add: feedSub("https://a.example/rss") }, { latest, publish })
  assert.equal(sent.length, 1)
  assert.equal(sent[0].kind, 10054)
  assert.deepEqual(sent[0].tags, [])
  assert.equal(sent[0].content, 'sealed:[["url","https://a.example/rss"]]')
  assert.ok(hasSub(subscriptionsState().list, feedSub("https://a.example/rss")))
})

test("a list whose private part can't be opened is never written over", async () => {
  forgetSubscriptions()
  const ctx = fakeCtx({ decryptOk: false })
  let sent = 0
  const latest = async () => ({ event: listEvent([], "sealed:[]"), checked: true })
  await assert.rejects(change(ctx, { add: feedSub("https://a/rss") }, { latest, publish: async () => { sent++ } }), /couldn't be opened/)
  assert.equal(sent, 0)
  assert.equal(subscriptionsState().unreadable, true)
})

test("a read-only sign-in can't write", async () => {
  forgetSubscriptions()
  await assert.rejects(change(fakeCtx({ readOnly: true }), { add: feedSub("https://a/rss") }, { latest: async () => ({}), publish: async () => {} }), /only read/)
})

test("removing what isn't there publishes nothing", async () => {
  forgetSubscriptions()
  let sent = 0
  const latest = async () => ({ event: listEvent([["url", "https://a/rss"]]), checked: true })
  await change(fakeCtx(), { remove: feedSub("https://b/rss") }, { latest, publish: async () => { sent++ } })
  assert.equal(sent, 0)
})

test("unsubscribing the last private show sends empty content, and the old ciphertext isn't reused", async () => {
  forgetSubscriptions()
  const sent = []
  const latest = async () => ({ event: listEvent([], 'sealed:[["url","https://a/rss"]]'), checked: true })
  const publish = async (_c, _k, tags, opts) => { sent.push(opts.content); return { event: listEvent(tags, opts.content, 300) } }
  await change(fakeCtx(), { remove: feedSub("https://a/rss") }, { latest, publish })
  assert.deepEqual(sent, [""])
})
