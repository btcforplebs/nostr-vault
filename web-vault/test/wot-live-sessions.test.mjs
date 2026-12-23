// Who counts as live on your web (net/wot-live-sessions.js): Apple's WotLiveSessionsTests. Made-up keys.
import test from "node:test"
import assert from "node:assert/strict"
import { npubEncode } from "nostr-tools/nip19"
import { announcesOf, byPerson, emptyLine, liveWords, prefixIndex, roomNames, roomPeople, roomSession, roomsToAsk, streamSessions } from "../src/net/wot-live-sessions.js"

const NOW = 1_900_000_000, A = "a".repeat(64), B = "b".repeat(64), C = "c".repeat(64), S = "5".repeat(64)
const web = new Set([A, B])
let n = 0
const stream = (o = {}) => ({ id: (++n).toString(16).padStart(64, "0"), kind: 30311, pubkey: o.by ?? S, created_at: o.at ?? NOW - 60,
  tags: [["d", o.d ?? "show"], ["status", o.status ?? "live"], ...(o.host ? [["p", o.host, "", o.role ?? "Host"]] : []), ...(o.tags ?? [])] })
const streams = (evs, o = {}) => streamSessions(evs, { web, blocked: new Set(), now: NOW, ...o })

test("a service's stream shows its host, with the page it gives", () => {
  const [s] = streams([stream({ host: A, tags: [["title", "Morning"], ["streaming", "https://www.shosho.live/x"], ["p", B, "", "Speaker"], ["p", C]] })])
  assert.deepEqual([s.kind, s.title, s.source, s.members, s.headcount, s.link, s.stream], ["stream", "Morning", "shosho.live", [A, B], 3, "https://www.shosho.live/x", null])
})

test("one the app can play carries the stream; with no page it links to zap.stream by who signed it", () => {
  const [s] = streams([stream({ by: A, tags: [["streaming", "https://cdn.example/live.m3u8"]] })])
  assert.equal(s.stream.streaming, "https://cdn.example/live.m3u8")
  const [t] = streams([stream({ by: A })])
  assert.match(t.link, /^https:\/\/zap\.stream\/naddr1/); assert.equal(t.stream, null); assert.equal(t.title, "Live stream")
})

test("a stranger naming your friend as a guest lights nobody up", () => {
  assert.deepEqual(streams([stream({ by: C, host: A, role: "Speaker" })]), [])
})

test("ended, or a blocked host, shows none", () => {
  assert.deepEqual(streams([stream({ host: A, status: "ended" })]), [])
  assert.deepEqual(streams([stream({ host: A })], { blocked: new Set([A]) }), [])
})

test("a stream signed by someone you blocked never makes a friend look live", () => {
  assert.deepEqual(streams([stream({ by: C, host: A })], { blocked: new Set([C]) }), [])
  assert.equal(streams([stream({ by: C, host: A })]).length, 1, "not blocked: it does")
})

test("a blocked guest isn't in it", () => {
  assert.deepEqual(streams([stream({ host: A, tags: [["p", B]] })], { blocked: new Set([B]) })[0].members, [A])
})

test("last started first, whichever announced last", () => {
  const evs = [stream({ d: "old", host: A, at: NOW, tags: [["starts", String(NOW - 5000)]] }), stream({ d: "new", host: B, at: NOW - 500, tags: [["starts", String(NOW - 600)]] })]
  assert.deepEqual(streams(evs).map(s => s.members[0]), [B, A])
})

test("a room by key prefix: only the one person it can be, marked as a maybe", () => {
  const two = "a".repeat(8) + "1".repeat(56), resolve = prefixIndex(new Set([A, B]))
  const s = roomSession({ name: "cafe", people: ["aaaaaaaa", B, "dddddddd"] }, { resolve, blocked: new Set() })
  assert.deepEqual([s.members, [...s.unconfirmed], s.headcount, s.link], [[A, B], [A], 3, "https://honey.hivetalk.org/meet/cafe"])
  assert.equal(roomSession({ name: "cafe", people: ["aaaaaaaa"] }, { resolve: prefixIndex(new Set([A, two])), blocked: new Set() }), null, "two people have it")
  assert.equal(roomSession({ name: "cafe", people: ["aaaaaaaa"] }, { resolve, blocked: new Set([A]) }), null)
})

test("announcements: the newest per room, and only HiveTalk's own pages", () => {
  const ev = (at, tags) => ({ kind: 30312, pubkey: C, created_at: at, tags })
  const a = announcesOf([ev(5, [["room", "x"], ["status", "open"], ["service", "https://evil.example/x"]]), ev(3, [["room", "x"], ["status", "closed"]]), ev(4, [["room", "y"], ["service", "https://honey.hivetalk.org/meet/y"]]), ev(9, [["summary", "no room"]])])
  assert.deepEqual([a.get("x").page, a.get("x").status, a.get("y").page, a.size], [null, "open", "https://honey.hivetalk.org/meet/y", 2])
  assert.equal(announcesOf([ev(1, [["room", "z"], ["service", "http://honey.hivetalk.org/meet/z"]])]).get("z").page, null)
})

test("rooms to ask: running ones always, then open ones announced today", () => {
  const an = (status, createdAt) => ({ status, createdAt })
  const announces = new Map([["running", an("closed", NOW)], ["open", an("open", NOW - 60)], ["newer", an(null, NOW - 5)], ["shut", an("Private", NOW)], ["stale", an("open", NOW - 90000)]])
  assert.deepEqual(roomsToAsk(["running"], announces, NOW, 40), ["running", "newer", "open"])
  assert.deepEqual(roomsToAsk(["running"], announces, NOW, 2), ["running", "newer"])
})

test("HiveTalk's answers", () => {
  assert.deepEqual(roomNames([{ name: "a" }, "b", { room_name: "c" }, { name: "hw_x" }, { name: "" }, 7, null]), ["a", "b", "c"])
  assert.deepEqual(roomNames({ rooms: ["a"] }), ["a"])
  assert.deepEqual(roomNames("nope"), [])
  assert.deepEqual(roomPeople([{ identity: "3d189911" }, { identity: "3d189911" }, { identity: "Guest" }, { identity: "x", metadata: JSON.stringify({ npub: npubEncode(B) }) }, { attributes: { pubkey: A.toUpperCase() } }, { metadata: "{", identity: "DEADBEEF" }, null]), ["3d189911", B, A])
  assert.deepEqual(roomPeople({ participants: [{ pubkey: A }] }), [A])
  assert.deepEqual(roomPeople({ participants: "no" }), [])
})

test("where someone is: their stream before their room", () => {
  const room = roomSession({ name: "r", people: [A, B] }, { resolve: prefixIndex(web), blocked: new Set() }), [s] = streams([stream({ host: A })])
  const at = byPerson([room, s])
  assert.deepEqual([at.get(A).kind, at.get(B).kind], ["stream", "room"])
})

test("the words, as the apps say them", () => {
  const name = pk => pk[0].toUpperCase(), base = { title: "Cafe", source: "HiveTalk", headcount: 1200, unconfirmed: new Set([A]) }
  const room = { ...base, kind: "room", members: [A, B, C] }, st = { ...base, kind: "stream", source: "zap.stream", headcount: 1, members: [B] }
  assert.deepEqual([liveWords.people(room, name), liveWords.detail(room), liveWords.headline(room, A), liveWords.headline(room, B), liveWords.place(room)],
    ["Maybe A, B +1", "Cafe · 1,200 here", "Maybe in this room: Cafe", "In room Cafe", "HiveTalk · 1,200 here"])
  assert.deepEqual([liveWords.people(st, name), liveWords.detail(st), liveWords.headline(st, B), liveWords.place(st)], ["B", "Cafe", "Live: Cafe", "zap.stream"])
  assert.deepEqual([emptyLine(true), emptyLine(false)], ["Nobody's live right now", "Checking who's live…"])
})
