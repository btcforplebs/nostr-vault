// Audio plan B8 (web): zaps name the song (a), the podcast item (NIP-73 i/k) or the comment (e). Pure tag rules and a
// fake wallet only: nothing here signs for real, posts or pays. iPhone AudioZapItemTests, Android AudioZapItemTest.
import { test } from "node:test"
import assert from "node:assert/strict"
import { audioZapItem, withItemTags } from "../src/readers/audio-zap-item.js"
import { podcastTarget, trackTarget } from "../src/readers/audio-comments.js"
import { zapRequestTemplate, zap, MAX_ZAP_SATS } from "../src/net/zaps.js"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

registerHooks({ load(url, context, next) {
  if (!url.endsWith(".jsx")) return next(url, context)
  const { code } = transformSync(fileURLToPath(url), readFileSync(fileURLToPath(url), "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
  return { format: "module", source: code, shortCircuit: true }
} })
const { zapWithFeedback } = await import("../src/components/ZapButton.jsx")

const artist = "a".repeat(64)
const address = `36787:${artist}:song-1`
const guid = "https://show.example/ep/1/"
const build = ({ noteId, address: a, item, lnurl = "lnurl1x" } = {}) =>
  zapRequestTemplate({ recipient: artist, noteId, address: a, amountMsat: 21_000, relays: ["wss://r.example"], lnurl, itemTags: item?.tags ?? [] }).tags

test("a song zap adds its a tag, before lnurl", () => {
  const item = audioZapItem(trackTarget(address))
  assert.deepEqual(item.tags, [["a", address]])
  assert.deepEqual(build({ item }), [["p", artist], ["relays", "wss://r.example"], ["amount", "21000"], ["a", address], ["lnurl", "lnurl1x"]])
})

test("an episode zap adds NIP-73 i and k; a show uses its show id", () => {
  const tags = build({ item: audioZapItem(podcastTarget("episode", guid, "https://show.example/ep/1")) })
  assert.ok(tags.some(t => JSON.stringify(t) === JSON.stringify(["i", `podcast:item:guid:${guid}`, "https://show.example/ep/1"])))
  assert.ok(tags.some(t => JSON.stringify(t) === JSON.stringify(["k", "podcast:item:guid"])))
  assert.ok(!tags.some(t => t[0] === "a" || t[0] === "e"))
  assert.deepEqual(tags.at(-1), ["lnurl", "lnurl1x"])
  assert.deepEqual(audioZapItem(podcastTarget("show", "feed-guid")).tags, [["i", "podcast:guid:feed-guid"], ["k", "podcast:guid"]])
})

test("a comment zap names the comment and its item; the comment, not the item, is what a second tap repeats", () => {
  const item = audioZapItem(podcastTarget("episode", guid), "c0ffee")
  const tags = build({ noteId: item.commentId, item })
  assert.deepEqual(tags[3], ["e", "c0ffee"])
  assert.ok(tags.some(t => t[0] === "i" && t[1] === `podcast:item:guid:${guid}`))
  assert.equal(item.pendingItem, null)
  assert.notEqual(audioZapItem(podcastTarget("episode", "one")).pendingItem, audioZapItem(podcastTarget("episode", "two")).pendingItem)
})

test("every existing zap request is unchanged byte for byte", () => {
  const before = (o) => [["p", artist], ["relays", "wss://r.example"], ["amount", "21000"], ...(o.e ? [["e", o.e]] : []), ...(o.a ? [["a", o.a]] : []), ["lnurl", "lnurl1x"]]
  assert.deepEqual(build({ noteId: "n1" }), before({ e: "n1" }))
  assert.deepEqual(build({ address: `30311:${artist}:live` }), before({ a: `30311:${artist}:live` }))
  assert.deepEqual(build({}), before({}))
  assert.deepEqual(build({ item: audioZapItem() }), build({}), "a Wavlake song names only the artist")
})

test("an item a never doubles the request's own a", () => {
  const tags = build({ address, item: audioZapItem(trackTarget(address)) })
  assert.equal(tags.filter(t => t[0] === "a").length, 1)
  assert.deepEqual(withItemTags([["p", "x"], ["lnurl", "l"]], [["i", "v"], ["i", "v"]]), [["p", "x"], ["i", "v"], ["lnurl", "l"]])
})

test("zap() asks the signer for a request with the item tags and keeps the amount guard (nothing signs or pays)", async () => {
  let signed = null, paid = null
  const ctx = {
    account: { relays: { read: ["wss://r.example"], write: [] } }, session: { pubkey: "b".repeat(64) },
    // Nothing signs: the fake records what it was asked to sign, then stops the zap there.
    signer: { signEvent: async t => { signed = t; throw new Error("stopped before signing") } },
  }
  const fetchImpl = async url => {
    const u = new URL(url)
    if (u.searchParams.get("amount")) return new Response(JSON.stringify({ pr: "lnbc210n1fake" }))
    return new Response(JSON.stringify({ tag: "payRequest", callback: "https://pay.example.com/cb", minSendable: 1000, maxSendable: 1e11, allowsNostr: true, nostrPubkey: "c".repeat(64) }))
  }
  const item = audioZapItem(trackTarget(address))
  await assert.rejects(zap(ctx, { recipient: artist, sats: MAX_ZAP_SATS + 1, item }, { wallet: { status: "ready" }, lnOf: async () => ({ lud16: "a@pay.example.com" }), fetchImpl, pay: async () => { paid = true } }), /1 to 10,000,000 sats/)
  assert.equal(signed, null, "over the cap: nothing signed")
  await assert.rejects(zap(ctx, { recipient: artist, sats: 21, item }, { wallet: { status: "ready", conn: {} }, lnOf: async () => ({ lud16: "a@pay.example.com" }), fetchImpl, pay: async (_, pr) => { paid = pr } }), /stopped before signing/)
  assert.equal(paid, null, "nothing paid")
  assert.ok(signed, "the request reached the signer")
  assert.ok(signed.tags.some(t => t[0] === "a" && t[1] === address))
  assert.equal(signed.kind, 9734)
})

test("zapWithFeedback passes the item to the zap", async () => {
  const calls = []
  const item = audioZapItem(trackTarget(address))
  await zapWithFeedback({}, { recipient: artist, sats: 21, item }, async (ctx, args) => { calls.push(args) })
  assert.equal(calls[0].item, item)
  await zapWithFeedback({}, { recipient: artist, sats: 21 }, async (ctx, args) => { calls.push(args) })
  assert.ok(!("item" in calls[1]), "no item: the call is as before")
})
