// Audio plan B7 (web): comments and likes on songs and podcast items. Pure tag and tally rules only: nothing here
// signs or posts. iPhone AudioCommentsTests and Android AudioCommentsTest, the same cases.
import { test } from "node:test"
import assert from "node:assert/strict"
import { commentFilters, commentTags, likeKind, likeTags, likeTemplate, commentTemplate, playerTarget, podcastTarget, tallyComments, trackTarget, isBotClient } from "../src/readers/audio-comments.js"
import { gateWeb } from "../src/net/web-gate.js"
import { muteSet } from "../src/net/blocks.js"

const key = c => c.repeat(64)
const me = key("0"), follow = key("1"), hop2 = key("2"), stranger = key("3"), artist = key("a"), blockedKey = key("5")
const web = gateWeb({ own: [me], web: [follow, blockedKey], loose: [hop2], blocked: muteSet([blockedKey], [["word", "spoiler"]]) })
const address = `36787:${artist}:song-1`
const track = trackTarget(address)
const episode = podcastTarget("episode", "https://show.example/ep/1/", "https://fountain.fm/episode/x")
const epValue = "podcast:item:guid:https://show.example/ep/1/"
let serial = 0
const ev = (kind, by, { at = 1_000, tags, content = "nice", id } = {}) => ({ id: id ?? `ev${++serial}`, pubkey: by, created_at: at, kind, tags, content })
const T = (events, t, now = 10_000_000) => tallyComments(events, t, web, now)
const epComment = (by, o = {}) => ev(1111, by, { ...o, tags: commentTags(episode) })

test("a track address must be kind:hexkey:d", () => {
  assert.ok(trackTarget(address))
  assert.equal(trackTarget(`36787:${artist}`), null)
  assert.equal(trackTarget("36787:nothex:song"), null)
  assert.equal(trackTarget(`x:${artist}:song`), null)
  assert.equal(trackTarget(`36787:${artist}:`), null)
  assert.equal(trackTarget(`36787:${artist}:a:b`).value, `36787:${artist}:a:b`)
  assert.equal(track.author, artist)
  assert.equal(track.kindValue, "36787")
})

test("filters read notes only for podcasts", () => {
  const t = commentFilters(track)
  assert.deepEqual(t[0].kinds, [1111, 7, 17]); assert.deepEqual(t[0]["#a"], [address]); assert.deepEqual(t[1]["#A"], [address])
  const p = commentFilters(episode)
  assert.deepEqual(p[0].kinds, [1, 1111, 7, 17]); assert.deepEqual(p[0]["#i"], [epValue]); assert.deepEqual(p[1]["#I"], [epValue])
})

test("comment, reply and like tags (NIP-22, NIP-25)", () => {
  assert.deepEqual(commentTags(episode, null, "wss://r"), [
    ["I", epValue, "https://fountain.fm/episode/x"], ["K", "podcast:item:guid"], ["i", epValue, "https://fountain.fm/episode/x"], ["k", "podcast:item:guid"]])
  assert.deepEqual(commentTags(track, null, "wss://r"), [
    ["A", address, "wss://r"], ["K", "36787"], ["P", artist], ["a", address, "wss://r"], ["k", "36787"], ["p", artist]])
  assert.deepEqual(commentTags(episode, { id: "c1", pubkey: follow, kind: 1 }, "wss://r"), [
    ["I", epValue, "https://fountain.fm/episode/x"], ["K", "podcast:item:guid"], ["e", "c1", "wss://r", follow], ["k", "1"], ["p", follow]])
  assert.equal(likeKind(track), 7)
  assert.deepEqual(likeTags(track), [["a", address], ["p", artist], ["k", "36787"]])
  assert.equal(likeKind(episode), 17)
  assert.deepEqual(likeTags(episode), [["i", epValue, "https://fountain.fm/episode/x"], ["k", "podcast:item:guid"]])
  assert.equal(likeTemplate(track).kind, 7)
  assert.equal(likeTemplate(episode).kind, 17)
  assert.equal(commentTemplate(track, "  hi ").content, "hi")
})

test("only web and hop 2 pass; blocks and mutes are out", () => {
  const t = T([epComment(follow), epComment(hop2), epComment(stranger), epComment(blockedKey), epComment(me), ev(1111, hop2, { tags: commentTags(episode), content: "big spoiler" })], episode)
  assert.deepEqual(new Set(t.comments.map(c => c.pubkey)), new Set([follow, hop2, me]))
  assert.equal(t.comments.length, 3)
})

test("likes count people, skip dislikes and other items", () => {
  const t = T([
    ev(17, follow, { tags: likeTags(episode), content: "+" }), ev(17, follow, { tags: likeTags(episode), content: "🔥" }),
    ev(7, hop2, { tags: likeTags(episode), content: "❤️" }), ev(17, me, { tags: likeTags(episode), content: "-" }),
    ev(17, me, { tags: [["i", "podcast:item:guid:other"], ["k", "podcast:item:guid"]] }),
  ], episode)
  assert.deepEqual(t.likers, new Set([follow, hop2]))
})

test("Fountain kind 1 counts for episodes, not tracks; boost bots and empty notes are dropped", () => {
  assert.equal(T([ev(1, follow, { tags: [["i", epValue], ["client", "Fountain"]] })], episode).comments.length, 1)
  assert.equal(T([ev(1, follow, { tags: [["a", address]] })], track).comments.length, 0)
  assert.equal(T([ev(1, follow, { tags: [["i", epValue], ["client", "BoostMeBuddy"]] }), ev(1, follow, { tags: [["i", epValue]], content: "  " })], episode).comments.length, 0)
  assert.ok(isBotClient("Boostr_Bot") && isBotClient("bullishBoosts") && !isBotClient("Fountain"))
})

test("replies group under the parent; orphans stay visible; NIP-10 reply marker for Fountain", () => {
  const parent = { id: "top", pubkey: follow, kind: 1111 }
  const t = T([
    epComment(follow, { at: 1_000, id: "top" }),
    ev(1111, hop2, { at: 1_200, tags: commentTags(episode, parent), id: "r2" }),
    ev(1111, me, { at: 1_100, tags: commentTags(episode, parent), id: "r1" }),
    ev(1111, hop2, { at: 1_300, tags: [["I", epValue], ["e", "missing"], ["k", "1111"]], id: "orphan" }),
  ], episode)
  assert.deepEqual(t.comments.map(c => c.id), ["orphan", "top"])
  assert.deepEqual(t.replies.get("top").map(c => c.id), ["r1", "r2"])
  assert.equal(t.count, 4)
  const f = T([ev(1, follow, { at: 1_000, tags: [["i", epValue]], id: "root" }), ev(1, hop2, { at: 1_100, tags: [["i", epValue], ["e", "root", "", "reply"]], id: "rep" })], episode)
  assert.deepEqual(f.comments.map(c => c.id), ["root"])
  assert.deepEqual(f.replies.get("root").map(c => c.id), ["rep"])
})

test("future-dated, duplicate and other-address events are dropped", () => {
  assert.deepEqual(T([epComment(follow, { at: 9_000, id: "a" }), epComment(follow, { at: 9_000, id: "a" }), epComment(follow, { at: 99_000, id: "future" })], episode, 10_000).comments.map(c => c.id), ["a"])
  const other = trackTarget(`36787:${artist}:song-2`)
  assert.equal(T([ev(1111, follow, { tags: commentTags(other) })], track).comments.length, 0)
})

test("the player's item names its target", () => {
  assert.equal(playerTarget({ source: { kind: "nostrTrack", id: address } }).value, address)
  assert.equal(playerTarget({ source: { kind: "episode", id: "g" }, pageUrl: "https://x" }).value, "podcast:item:guid:g")
  assert.equal(playerTarget({ id: "wavlake-song" }), null)
})
